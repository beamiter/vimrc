//! Non-recursive watches for ignore inputs outside the visible tree.
use anyhow::{Result, bail};
use notify::{RecommendedWatcher, RecursiveMode, Watcher};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};

const MAX_ANCESTORS: usize = 32;
const MAX_POINTER_BYTES: u64 = 8192;

type Sources = HashMap<PathBuf, HashSet<PathBuf>>;
type ActiveScope = Arc<Mutex<Option<(PathBuf, Sources)>>>;

pub struct PolicyWatcher {
    watcher: RecommendedWatcher,
    scope: ActiveScope,
    dirs: HashSet<PathBuf>,
}

impl PolicyWatcher {
    pub fn new(notify_scope: impl Fn(PathBuf) + Send + 'static) -> Option<Self> {
        let scope: ActiveScope = Arc::new(Mutex::new(None));
        let read_scope = scope.clone();
        let watcher = notify::recommended_watcher(move |event: notify::Result<notify::Event>| {
            let Ok(event) = event else { return };
            if !crate::watch::listing_can_change(event.kind) {
                return;
            }
            let Ok(scope) = read_scope.lock() else { return };
            let Some((root, sources)) = scope.as_ref() else {
                return;
            };
            if event.paths.iter().any(|path| {
                path.parent()
                    .and_then(|dir| sources.get(dir))
                    .is_some_and(|paths| paths.contains(path))
            }) {
                notify_scope(root.clone());
            }
        })
        .ok()?;
        Some(Self {
            watcher,
            scope,
            dirs: HashSet::new(),
        })
    }

    pub fn set_scope(&mut self, root: Option<&Path>) -> Result<()> {
        if root.is_some_and(|path| !path.is_absolute() || !path.is_dir()) {
            bail!("ignore watch root is not an absolute directory");
        }
        let mut scope = self.scope.lock().expect("policy watch lock poisoned");
        *scope = None;
        drop(scope);
        let mut sources = root.map_or_else(HashMap::new, policy_sources);
        self.dirs.retain(|dir| {
            if sources.contains_key(dir) {
                return true;
            }
            let _ = self.watcher.unwatch(dir);
            false
        });
        // Keep successful subscriptions if an individual filesystem rejects one.
        let mut missing = 0;
        sources.retain(|dir, _| {
            if self.dirs.contains(dir) {
                return true;
            }
            if self.watcher.watch(dir, RecursiveMode::NonRecursive).is_ok() {
                self.dirs.insert(dir.clone());
                true
            } else {
                missing += 1;
                false
            }
        });
        *self.scope.lock().expect("policy watch lock poisoned") =
            root.map(|root| (root.to_path_buf(), sources));
        if missing != 0 {
            bail!("could not watch {missing} ignore policy directories");
        }
        Ok(())
    }
}

fn add_source(sources: &mut Sources, dir: &Path, filename: &str) {
    if let Ok(dir) = dir.canonicalize() {
        sources
            .entry(dir.clone())
            .or_default()
            .insert(dir.join(filename));
    }
}

fn policy_sources(root: &Path) -> Sources {
    let mut sources = HashMap::new();
    let mut found_git = false;
    for (depth, dir) in root.ancestors().take(MAX_ANCESTORS + 1).enumerate() {
        if depth != 0 {
            add_source(&mut sources, dir, ".ignore");
            if !found_git {
                add_source(&mut sources, dir, ".gitignore");
            }
        }
        if !found_git {
            let marker = dir.join(".git");
            if let Some(common) = common_git_dir(&marker) {
                found_git = true;
                // A normal or linked Git worktree resolves info/exclude
                // through the common directory. Send this view's own root,
                // not the checkout that happens to own the Git metadata.
                add_source(&mut sources, &common.join("info"), "exclude");
            }
        }
    }
    sources
}

fn read_pointer(path: &Path) -> Option<String> {
    if !fs::metadata(path).ok()?.is_file() {
        return None;
    }
    let mut text = String::new();
    File::open(path)
        .ok()?
        .take(MAX_POINTER_BYTES + 1)
        .read_to_string(&mut text)
        .ok()?;
    (text.len() as u64 <= MAX_POINTER_BYTES).then_some(text)
}

fn common_git_dir(marker: &Path) -> Option<PathBuf> {
    let dir = if marker.is_dir() && marker.join("HEAD").is_file() {
        marker.to_path_buf()
    } else {
        let pointer = read_pointer(marker)?;
        let path = pointer.strip_prefix("gitdir: ")?.trim_end();
        if path.is_empty() {
            return None;
        }
        marker.parent()?.join(path)
    };
    if !dir.join("HEAD").is_file() {
        return None;
    }
    let common = read_pointer(&dir.join("commondir"));
    let common = common
        .as_deref()
        .map(str::trim_end)
        .filter(|p| !p.is_empty());
    common.map_or_else(
        || dir.canonicalize().ok(),
        |p| dir.join(p).canonicalize().ok(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn maps_relative_gitdir_and_commondir_to_the_linked_views_exclude() {
        let temp = tempfile::tempdir().unwrap();
        let base = temp.path().canonicalize().unwrap();
        let metadata = base.join("main/.git");
        let worktree_gitdir = metadata.join("worktrees/linked");
        let linked = base.join("linked");
        let view = linked.join("src/deep");
        fs::create_dir_all(metadata.join("info")).unwrap();
        fs::create_dir_all(&worktree_gitdir).unwrap();
        fs::create_dir_all(&view).unwrap();
        fs::write(worktree_gitdir.join("HEAD"), "ref: refs/heads/example\n").unwrap();
        fs::write(worktree_gitdir.join("commondir"), "../..\n").unwrap();
        fs::write(
            linked.join(".git"),
            "gitdir: ../main/.git/worktrees/linked\n",
        )
        .unwrap();

        let sources = policy_sources(&view);
        assert!(sources[&metadata.join("info")].contains(&metadata.join("info/exclude")));
        assert!(sources[&linked].contains(&linked.join(".gitignore")));
        assert!(sources[&linked.join("src")].contains(&linked.join("src/.gitignore")));
        assert!(!sources[&base].contains(&base.join(".gitignore")));
        assert!(sources[&base].contains(&base.join(".ignore")));
        assert!(!sources.contains_key(&view));
    }
}
