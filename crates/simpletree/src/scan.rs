use crate::protocol::{Entry, Event, normalize_page};
use crate::server::{EventTx, send_event_unless_cancelled};
use anyhow::{Context, Result, bail};
use ignore::WalkBuilder;
use std::cmp::Ordering;
use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::UNIX_EPOCH;
use tokio_util::sync::CancellationToken;

#[derive(Debug, Default)]
pub struct ScanResult {
    pub entries: Vec<Entry>,
    pub warnings: Vec<String>,
}

const MAX_CACHED_DIRS: usize = 256;

pub type CacheKey = (PathBuf, bool, bool, bool);

pub fn cache_key(path: &Path, options: ScanOptions) -> CacheKey {
    (
        path.to_path_buf(),
        options.show_hidden,
        options.git_ignore,
        options.meta,
    )
}

#[derive(Default)]
struct CacheInner {
    map: HashMap<CacheKey, Arc<ScanResult>>,
    epoch: u64,
}

/// Sorted listing cache for directories that are currently watched — only a
/// watch provides the invalidation signal that makes reuse safe. The epoch
/// guards against a scan finishing after its directory was invalidated.
#[derive(Clone, Default)]
pub struct ScanCache {
    inner: Arc<Mutex<CacheInner>>,
}

impl ScanCache {
    pub fn get(&self, key: &CacheKey) -> Option<Arc<ScanResult>> {
        self.inner.lock().ok()?.map.get(key).cloned()
    }

    pub fn epoch(&self) -> u64 {
        self.inner.lock().map(|inner| inner.epoch).unwrap_or(0)
    }

    /// Store a result unless any invalidation happened since `epoch` was read.
    pub fn store_if_epoch(&self, key: CacheKey, result: Arc<ScanResult>, epoch: u64) {
        let Ok(mut inner) = self.inner.lock() else {
            return;
        };
        if inner.epoch != epoch {
            return;
        }
        if inner.map.len() >= MAX_CACHED_DIRS {
            // Simple pressure valve; refills quickly from watched dirs.
            inner.map.clear();
        }
        inner.map.insert(key, result);
    }

    pub fn evict_dir(&self, dir: &Path) {
        if let Ok(mut inner) = self.inner.lock() {
            inner.epoch = inner.epoch.wrapping_add(1);
            inner.map.retain(|key, _| key.0 != dir);
        }
    }

    pub fn clear(&self) {
        if let Ok(mut inner) = self.inner.lock() {
            inner.epoch = inner.epoch.wrapping_add(1);
            inner.map.clear();
        }
    }
}

#[derive(Debug, Clone, Copy)]
pub struct ScanOptions {
    pub show_hidden: bool,
    pub git_ignore: bool,
    pub meta: bool,
}

pub fn scan_directory(
    path: &Path,
    options: ScanOptions,
    cancel: &CancellationToken,
) -> Result<ScanResult> {
    let metadata = fs::metadata(path)
        .with_context(|| format!("failed to inspect directory: {}", path.display()))?;
    if !metadata.is_dir() {
        bail!("not a directory: {}", path.display());
    }
    fs::read_dir(path).with_context(|| format!("failed to read directory: {}", path.display()))?;

    let mut builder = WalkBuilder::new(path);
    builder
        .follow_links(false)
        .hidden(!options.show_hidden)
        .ignore(options.git_ignore)
        .git_ignore(options.git_ignore)
        .git_global(options.git_ignore)
        .git_exclude(options.git_ignore)
        .parents(options.git_ignore)
        .max_depth(Some(1));

    let mut result = ScanResult::default();
    for dent in builder.build() {
        if cancel.is_cancelled() {
            return Ok(ScanResult::default());
        }

        // One unreadable child must not fail the whole listing; report and move on.
        let dent = match dent {
            Ok(dent) => dent,
            Err(error) => {
                result
                    .warnings
                    .push(format!("skipped unreadable entry: {error}"));
                continue;
            }
        };
        if dent.depth() == 0 {
            continue;
        }

        let entry_path = dent.path().to_path_buf();
        let Some(raw_name) = entry_path.file_name() else {
            continue;
        };
        let name = raw_name.to_string_lossy();
        let non_utf8 = raw_name.to_str().is_none();
        if non_utf8 {
            result
                .warnings
                .push(format!("entry name is not valid UTF-8: {name}"));
        }

        let file_type = dent.file_type();
        let is_symlink = file_type.is_some_and(|kind| kind.is_symlink());
        let is_dir = match file_type {
            Some(kind) if kind.is_dir() => true,
            Some(kind) if kind.is_symlink() => {
                fs::metadata(&entry_path).is_ok_and(|metadata| metadata.is_dir())
            }
            Some(_) => false,
            None => fs::metadata(&entry_path).is_ok_and(|metadata| metadata.is_dir()),
        };

        let mut entry = Entry::new(
            name.into_owned(),
            entry_path.to_string_lossy().into_owned(),
            is_dir,
        );
        entry.is_symlink = is_symlink;
        entry.non_utf8 = non_utf8;
        if options.meta {
            // lstat the entry itself; a broken symlink still gets its own metadata.
            if let Ok(metadata) = fs::symlink_metadata(&entry_path) {
                if metadata.is_file() {
                    entry.size = Some(metadata.len());
                }
                entry.mtime = metadata
                    .modified()
                    .ok()
                    .and_then(|time| time.duration_since(UNIX_EPOCH).ok())
                    .map(|elapsed| elapsed.as_secs() as i64);
            }
        }
        result.entries.push(entry);
    }

    result.entries = sort_entries(result.entries);
    Ok(result)
}

pub fn sort_entries(entries: Vec<Entry>) -> Vec<Entry> {
    let mut keyed: Vec<(String, Entry)> = entries
        .into_iter()
        .map(|entry| (entry.name.to_lowercase(), entry))
        .collect();

    keyed.sort_unstable_by(compare_keyed_entries);
    keyed.into_iter().map(|(_, entry)| entry).collect()
}

fn compare_keyed_entries(left: &(String, Entry), right: &(String, Entry)) -> Ordering {
    right
        .1
        .is_dir
        .cmp(&left.1.is_dir)
        .then_with(|| left.0.cmp(&right.0))
        .then_with(|| left.1.name.cmp(&right.1.name))
        .then_with(|| left.1.path.cmp(&right.1.path))
}

pub async fn emit_entries(
    id: u64,
    result: &ScanResult,
    page: usize,
    out: &EventTx,
    cancel: &CancellationToken,
) -> Result<()> {
    let page = normalize_page(page);
    // Borrow each page from the snapshot. Even an empty directory sends
    // one final event, with any warnings collected during the scan.
    let mut entries = result.entries.as_slice();
    loop {
        let (chunk, rest) = entries.split_at(page.min(entries.len()));
        let done = rest.is_empty();
        let event = Event::ListChunk {
            id,
            done,
            entries: chunk,
            warnings: if done { &result.warnings } else { &[] },
        };
        if !send_event_unless_cancelled(out, &event, cancel).await? || done {
            break;
        }
        entries = rest;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn disabling_ignore_filter_reveals_dot_ignore_entries() {
        for inherited in [false, true] {
            let dir = tempfile::tempdir().unwrap();
            let root = dir.path().join("root");
            fs::create_dir(&root).unwrap();
            let config_root = if inherited {
                dir.path()
            } else {
                root.as_path()
            };
            fs::write(config_root.join(".ignore"), "ignored.txt\n").unwrap();
            fs::write(root.join("ignored.txt"), "payload").unwrap();
            fs::write(root.join("visible.txt"), "payload").unwrap();
            for filtering in [true, false] {
                let result = scan_directory(
                    &root,
                    ScanOptions {
                        show_hidden: false,
                        git_ignore: filtering,
                        meta: false,
                    },
                    &CancellationToken::new(),
                )
                .unwrap();
                let names: Vec<_> = result
                    .entries
                    .iter()
                    .map(|entry| entry.name.as_str())
                    .collect();
                assert!(names.contains(&"visible.txt"));
                assert_eq!(names.contains(&"ignored.txt"), !filtering);
                assert!(
                    !names.contains(&".ignore"),
                    "hidden-file toggle remains independent"
                );
            }
        }
    }

    fn entry(name: &str, is_dir: bool) -> Entry {
        Entry::new(name.to_owned(), format!("/tmp/{name}"), is_dir)
    }

    #[tokio::test]
    async fn listing_a_snapshot_keeps_order_and_sends_warnings_only_at_the_end() {
        let mut snapshot = ScanResult {
            entries: Vec::new(),
            warnings: vec!["unreadable".into()],
        };
        for name in ["", "a", "b", "中文", "d"] {
            if !name.is_empty() {
                snapshot.entries.push(entry(name, false));
            }
            // Reuse the same listing for different page sizes. Exercise
            // empty, partial and exactly full final pages.
            for page in [1, 2, 3] {
                let (tx, mut rx) = tokio::sync::mpsc::channel(5);
                let out = EventTx::new(tx);
                emit_entries(7, &snapshot, page, &out, &CancellationToken::new())
                    .await
                    .unwrap();
                let pages = snapshot.entries.len().div_ceil(page).max(1);
                for i in 0..pages {
                    let line = rx.try_recv().unwrap();
                    let event: serde_json::Value = serde_json::from_str(&line).unwrap();
                    let end = snapshot.entries.len().min((i + 1) * page);
                    let mut expected = serde_json::json!({
                        "type": "list_chunk", "id": 7,
                        "entries": &snapshot.entries[i * page..end], "done": i + 1 == pages,
                    });
                    if i + 1 == pages {
                        expected["warnings"] = serde_json::json!(["unreadable"]);
                    }
                    assert_eq!(event, expected);
                }
                assert!(rx.try_recv().is_err());
            }
        }
    }

    #[tokio::test]
    async fn cancelling_a_blocked_listing_leaves_the_final_page_unsent() {
        let snapshot = ScanResult {
            entries: vec![entry("a", false), entry("b", false)],
            warnings: vec!["unreadable".into()],
        };
        let (tx, mut rx) = tokio::sync::mpsc::channel(1);
        let out = EventTx::new(tx);
        let cancel = CancellationToken::new();
        let mut sending = std::pin::pin!(emit_entries(7, &snapshot, 1, &out, &cancel));
        tokio::select! {
            result = &mut sending => panic!("second page did not block: {result:?}"),
            first = rx.recv() => assert!(first.is_some()),
        }
        cancel.cancel();
        sending.await.unwrap();
        assert!(rx.try_recv().is_err());
        assert!(!out.is_stalled());
    }

    #[test]
    fn cache_serves_stored_results_and_eviction_is_scoped() {
        let cache = ScanCache::default();
        let key_a = (PathBuf::from("/a"), false, true, false);
        let key_b = (PathBuf::from("/b"), false, true, false);
        let epoch = cache.epoch();
        cache.store_if_epoch(key_a.clone(), Arc::new(ScanResult::default()), epoch);
        cache.store_if_epoch(key_b.clone(), Arc::new(ScanResult::default()), epoch);
        assert!(cache.get(&key_a).is_some());

        cache.evict_dir(Path::new("/a"));
        assert!(cache.get(&key_a).is_none());
        assert!(cache.get(&key_b).is_some());

        cache.clear();
        assert!(cache.get(&key_b).is_none());
    }

    #[test]
    fn stale_scans_do_not_repopulate_the_cache() {
        let cache = ScanCache::default();
        let key = (PathBuf::from("/a"), false, true, false);
        let epoch = cache.epoch();
        cache.evict_dir(Path::new("/a"));
        cache.store_if_epoch(key.clone(), Arc::new(ScanResult::default()), epoch);
        assert!(cache.get(&key).is_none());
    }

    #[test]
    fn sorting_is_directory_first_case_insensitive_and_deterministic() {
        let entries = vec![
            entry("b", false),
            entry("a", false),
            entry("A", false),
            entry("z", true),
            entry("Z", true),
        ];
        let entries = sort_entries(entries);

        let names: Vec<_> = entries.iter().map(|entry| entry.name.as_str()).collect();
        assert_eq!(names, ["Z", "z", "A", "a", "b"]);
    }
}
