use grep_matcher::Matcher;
use grep_searcher::{BinaryDetection, SearcherBuilder, sinks::UTF8};
use ignore::{WalkBuilder, overrides::OverrideBuilder};
use jvide_io::{EventWriter, read_request_line};
use nucleo_matcher::{
    Config, Matcher as NucleoMatcher, Utf32Str,
    pattern::{CaseMatching, Normalization, Pattern},
};
use serde::{Deserialize, Serialize};
use std::{
    cmp::Reverse,
    collections::{BTreeMap, BinaryHeap, HashMap},
    io,
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, AtomicUsize, Ordering},
    },
    time::{Duration, Instant},
};
use tokio::{
    io::{AsyncRead, AsyncWrite, BufReader},
    sync::RwLock,
};
use tokio_util::sync::CancellationToken;

mod cache_epochs;
use cache_epochs::{RootEpoch, RootEpochs, affected, mutation_paths};

// ─────────────────── Protocol ───────────────────

#[derive(Debug, Deserialize)]
#[serde(tag = "type")]
enum Request {
    #[serde(rename = "files")]
    Files {
        id: u64,
        root: String,
        #[serde(default)]
        query: String,
        #[serde(default = "default_max")]
        max: usize,
        #[serde(default)]
        hidden: bool,
        #[serde(default)]
        no_ignore: bool,
        #[serde(default)]
        include_globs: Vec<String>,
        #[serde(default)]
        exclude_globs: Vec<String>,
        /// Worker threads for the walk and the scoring; 0 means "one per
        /// core".  An older daemon ignores the field, and an older plugin
        /// omits it, so both directions land on the default.
        #[serde(default)]
        threads: usize,
    },
    #[serde(rename = "grep")]
    Grep {
        id: u64,
        root: String,
        pattern: String,
        #[serde(default)]
        regex: bool,
        #[serde(default)]
        ignore_case: bool,
        #[serde(default = "default_max")]
        max: usize,
        #[serde(default)]
        hidden: bool,
        #[serde(default)]
        no_ignore: bool,
        #[serde(default)]
        include_globs: Vec<String>,
        #[serde(default)]
        exclude_globs: Vec<String>,
        /// Opt in to partial `done: false` batches.  The plugin sets it only
        /// after the handshake advertises `stream`, so an older plugin paired
        /// with this daemon keeps getting exactly one reply per request.
        #[serde(default)]
        stream: bool,
        /// Opt in to sharing the file finder's list of the tree instead of
        /// walking it again, and to publishing this grep's own walk into it.
        /// Off by default so an older plugin — which cannot know the list is
        /// at most CACHE_TTL_SECS old — keeps walking for every request.
        #[serde(default)]
        file_cache: bool,
        #[serde(default)]
        threads: usize,
    },
    #[serde(rename = "invalidate_files")]
    InvalidateFiles { id: u64, paths: Vec<String> },
    #[serde(rename = "cancel")]
    Cancel { id: u64 },
    /// Capability handshake.  The Vim side sends this once per daemon start and
    /// gates optional features on the answer, so an older daemon paired with a
    /// newer plugin degrades instead of misbehaving.
    #[serde(rename = "ping")]
    Ping {
        #[serde(default)]
        id: u64,
    },
}

fn default_max() -> usize {
    200
}

/// How many worker threads a request may use.
///
/// The walk and the scoring were both pinned at `num_cpus().min(8)`: a
/// deliberate cap when eight cores was a big machine, and three quarters of a
/// 32-core box left idle now.  0 (the default) means one per core; an explicit
/// value is clamped to something a stray configuration cannot turn into
/// thousands of threads.
fn worker_threads(requested: usize) -> usize {
    const MAX_THREADS: usize = 64;
    if requested == 0 {
        num_cpus::get().clamp(1, MAX_THREADS)
    } else {
        requested.clamp(1, MAX_THREADS)
    }
}

/// Bumped whenever the wire format changes in a way the Vim side must know
/// about.  v1 was the implicit, un-negotiated format.  v4 added streamed grep
/// batches and the `total_exact` field on `grep_result`.
const PROTOCOL_VERSION: u32 = 4;

#[derive(Debug, Serialize)]
#[serde(tag = "type")]
enum Event {
    #[serde(rename = "files_result")]
    FilesResult {
        id: u64,
        items: Vec<FileItem>,
        done: bool,
        total: usize,
        capped: bool,
        elapsed_ms: u128,
    },
    #[serde(rename = "grep_result")]
    GrepResult {
        id: u64,
        items: Vec<GrepItem>,
        done: bool,
        total: usize,
        capped: bool,
        /// False when the scan ceiling stopped the walk, which makes `total` a
        /// lower bound.  The Vim side defaults it to true, so an older daemon
        /// — which reports `total == items.len()` and can only ever render
        /// `200+ results` — keeps its old, non-committal wording.
        total_exact: bool,
        elapsed_ms: u128,
    },
    #[serde(rename = "files_invalidated")]
    FilesInvalidated { id: u64 },
    #[serde(rename = "error")]
    Error { id: u64, message: String },
    #[serde(rename = "pong")]
    Pong {
        id: u64,
        protocol_version: u32,
        version: &'static str,
        capabilities: BTreeMap<&'static str, bool>,
    },
}

fn capabilities() -> BTreeMap<&'static str, bool> {
    BTreeMap::from([
        ("files", true),
        ("grep", true),
        ("cancel", true),
        ("match_indices", true),
        ("path_globs", true),
        ("stream", true),
        ("grep_cache", true),
        ("invalidate_files", true),
    ])
}

#[derive(Debug, Serialize, Clone)]
struct FileItem {
    path: String,
    score: i64,
    /// Char indices into `path` matched by the query, for highlighting.
    indices: Vec<usize>,
}

/// The derived ordering is load-bearing, not incidental: the fields are laid
/// out so that `Ord` *is* the (path, lnum, col) result order, which lets a
/// bounded heap keep exactly the first `max` results a complete sort would
/// have produced.  Reordering these fields silently reorders the panel.
#[derive(Debug, Serialize, Clone, PartialEq, Eq, PartialOrd, Ord)]
struct GrepItem {
    path: String,
    lnum: usize,
    col: usize,
    /// 1-based exclusive byte offset of the match end within `text`.
    col_end: usize,
    text: String,
    /// Omitted for incomplete lines and for non-editable matches. A consumer
    /// must never treat one legacy (col, col_end) as all hits on the line.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    spans: Vec<[usize; 2]>,
    #[serde(skip)]
    truncated: bool,
}

/// Cap stored line length so minified/generated files don't flood the UI.
const MAX_LINE_BYTES: usize = 512;
// Keep a dense regex from expanding every byte of 5,000 rows into a JSON
// array. Navigation still works when a line is too dense for a batch edit.
const MAX_SPANS_PER_LINE: usize = 64;

fn grep_line(line: &str) -> (&str, bool) {
    let trimmed = line.strip_suffix('\n').unwrap_or(line);
    let trimmed = trimmed.strip_suffix('\r').unwrap_or(trimmed);
    if trimmed.len() <= MAX_LINE_BYTES {
        return (trimmed, false);
    }
    let mut end = MAX_LINE_BYTES;
    while end > 0 && !trimmed.is_char_boundary(end) {
        end -= 1;
    }
    (&trimmed[..end], true)
}

impl GrepItem {
    fn fill_spans(&mut self, matcher: &grep_regex::RegexMatcher) {
        if self.truncated || self.col >= self.col_end {
            return;
        }
        let mut spans = Vec::new();
        let mut complete = true;
        let result = matcher.find_iter(self.text.as_bytes(), |m| {
            if m.is_empty() || spans.len() >= MAX_SPANS_PER_LINE {
                complete = false;
                return false;
            }
            spans.push([m.start() + 1, m.end() + 1]);
            true
        });
        if result.is_ok() && complete && spans.first() == Some(&[self.col, self.col_end]) {
            self.spans = spans;
        }
    }
}

// ─────────────────── File cache ───────────────────

const CACHE_TTL_SECS: u64 = 30;

/// Upper bound on how many distinct roots stay cached.  The daemon outlives
/// every search, and each entry retains the full path list of a project; left
/// alone the map grew for the whole session, since the TTL only decided
/// whether an entry was *fresh*, never whether it was still worth keeping.
/// Four keys exist per root (hidden × no_ignore), so this holds a handful of
/// projects with their toggles.
const CACHE_MAX_ROOTS: usize = 16;

struct CacheEntry {
    root: PathBuf,
    files: Arc<Vec<String>>,
    created: Instant,
}

#[derive(Default)]
struct CacheState {
    entries: HashMap<String, CacheEntry>,
    epochs: RootEpochs,
}

type FileCache = Arc<RwLock<CacheState>>;

async fn invalidate_file_cache(cache: &FileCache, paths: &[PathBuf]) {
    let mut state = cache.write().await;
    state
        .entries
        .retain(|_, entry| !affected(&entry.root, paths));
    state.epochs.invalidate(paths);
}

struct TrackedRoot {
    path: PathBuf,
    epoch: RootEpoch,
}

async fn begin_file_search(cache: &FileCache, raw_root: &str) -> Result<TrackedRoot, String> {
    let path = validate_root(raw_root)?;
    let epoch = cache.write().await.epochs.begin(&path);
    Ok(TrackedRoot { path, epoch })
}

/// Drop entries that can no longer be served from cache, then enforce the
/// size bound by evicting the oldest.  Called while inserting, so the write
/// lock is already held and the cost is paid on a path that just walked a
/// whole directory tree.
fn prune_cache(cache: &mut HashMap<String, CacheEntry>) {
    cache.retain(|_, entry| entry.created.elapsed().as_secs() < CACHE_TTL_SECS);
    while cache.len() > CACHE_MAX_ROOTS {
        let Some(oldest) = cache
            .iter()
            .min_by_key(|(_, entry)| entry.created)
            .map(|(key, _)| key.clone())
        else {
            break;
        };
        cache.remove(&oldest);
    }
}

/// Everything that decides which files a walk yields, and how many threads
/// yield them.  Grouped because every one of them belongs in the cache key:
/// two walks that disagree on any of the first four are not the same list.
struct WalkOptions<'a> {
    hidden: bool,
    no_ignore: bool,
    include_globs: &'a [String],
    exclude_globs: &'a [String],
    threads: usize,
}

/// The cache key for one set of walk options.
///
/// Grep now reads and writes the same cache as the file finder, so the key has
/// to be derived in exactly one place: two callers that disagreed by a field
/// would share an entry that does not describe the same tree.
fn walk_cache_key(
    root_path: &std::path::Path,
    options: &WalkOptions<'_>,
) -> Result<String, String> {
    serde_json::to_string(&(
        root_path.to_string_lossy(),
        options.hidden,
        options.no_ignore,
        options.include_globs,
        options.exclude_globs,
    ))
    .map_err(|error| format!("could not build file-cache key: {error}"))
}

/// The cached file list for these walk options, if a fresh one exists.
///
/// Never walks.  A caller that misses here does what it did unconditionally
/// before — walk — so a cold cache costs nothing but the lookup.
async fn cached_files(
    cache: &FileCache,
    root: &TrackedRoot,
    key: &str,
) -> Option<Arc<Vec<String>>> {
    let state = cache.read().await;
    let entry = state.entries.get(key)?;
    (root.epoch.is_current()
        && entry.root == root.path
        && entry.created.elapsed().as_secs() < CACHE_TTL_SECS)
        .then(|| Arc::clone(&entry.files))
}

async fn publish_files(
    cache: &FileCache,
    root: &TrackedRoot,
    key: String,
    files: Arc<Vec<String>>,
    token: &CancellationToken,
) -> bool {
    let mut state = cache.write().await;
    if !root.epoch.is_current() || token.is_cancelled() {
        return false;
    }
    state.entries.insert(
        key,
        CacheEntry {
            root: root.path.clone(),
            files,
            created: Instant::now(),
        },
    );
    prune_cache(&mut state.entries);
    true
}

async fn get_or_walk_files(
    cache: &FileCache,
    root: &TrackedRoot,
    options: &WalkOptions<'_>,
    token: &CancellationToken,
) -> Result<Option<Arc<Vec<String>>>, String> {
    let WalkOptions {
        hidden,
        no_ignore,
        include_globs,
        exclude_globs,
        threads,
    } = *options;
    let root_path = root.path.clone();
    let cache_key = walk_cache_key(&root_path, options)?;
    // The key includes the complete validated glob snapshot. Compile it
    // only on a cache miss, not on every keystroke.
    if let Some(files) = cached_files(cache, root, &cache_key).await {
        return Ok(Some(files));
    }
    if !root.epoch.is_current() || token.is_cancelled() {
        return Ok(None);
    }

    let overrides = build_path_overrides(&root_path, include_globs, exclude_globs)?;
    // Walk in blocking thread to avoid stalling the async runtime
    let token_clone = token.clone();
    let epoch = root.epoch.clone();
    let files = tokio::task::spawn_blocking(move || {
        let mut builder = WalkBuilder::new(&root_path);
        builder
            .hidden(!hidden)
            .threads(worker_threads(threads))
            .overrides(overrides);
        if no_ignore {
            builder
                .ignore(false)
                .git_ignore(false)
                .git_global(false)
                .git_exclude(false);
        }

        let (file_tx, file_rx) = std::sync::mpsc::channel::<String>();
        builder.build_parallel().run(|| {
            let file_tx = file_tx.clone();
            let root_path = root_path.clone();
            let token = token_clone.clone();
            let epoch = epoch.clone();
            Box::new(move |entry| {
                if token.is_cancelled() || !epoch.is_current() {
                    return ignore::WalkState::Quit;
                }
                let entry = match entry {
                    Ok(e) => e,
                    Err(_) => return ignore::WalkState::Continue,
                };
                if !entry.file_type().is_some_and(|ft| ft.is_file()) {
                    return ignore::WalkState::Continue;
                }
                if let Ok(rel) = entry.path().strip_prefix(&root_path) {
                    let _ = file_tx.send(rel.to_string_lossy().into_owned());
                }
                ignore::WalkState::Continue
            })
        });
        drop(file_tx);

        if token_clone.is_cancelled() || !epoch.is_current() {
            return None;
        }
        let mut files: Vec<String> = file_rx.into_iter().collect();
        files.sort();
        Some(files)
    })
    .await
    .map_err(|e| format!("file scan failed: {e}"))?;

    let Some(files) = files else {
        return Ok(None);
    };

    let files = Arc::new(files);
    Ok(
        publish_files(cache, root, cache_key, Arc::clone(&files), token)
            .await
            .then_some(files),
    )
}

fn validate_root(root: &str) -> Result<PathBuf, String> {
    let path = PathBuf::from(root);
    let canonical = path
        .canonicalize()
        .map_err(|e| format!("cannot access root {root:?}: {e}"))?;
    if !canonical.is_dir() {
        return Err(format!("search root is not a directory: {root}"));
    }
    Ok(canonical)
}

const MAX_PATH_GLOBS: usize = 256;
const MAX_PATH_GLOB_BYTES: usize = 4096;

/// Build one native `ignore` override set for both file finding and grep.
/// Positive overrides are includes; a leading `!` turns a pattern into an
/// exclusion.  The Vim API keeps those in separate lists so a typo cannot
/// silently invert a filter.
fn build_path_overrides(
    root: &std::path::Path,
    include_globs: &[String],
    exclude_globs: &[String],
) -> Result<ignore::overrides::Override, String> {
    if include_globs.len() + exclude_globs.len() > MAX_PATH_GLOBS {
        return Err(format!("too many path globs (maximum {MAX_PATH_GLOBS})"));
    }

    let mut builder = OverrideBuilder::new(root);
    for (kind, patterns) in [("include", include_globs), ("exclude", exclude_globs)] {
        for pattern in patterns {
            if pattern.is_empty() {
                return Err(format!("{kind} glob must not be empty"));
            }
            if pattern.len() > MAX_PATH_GLOB_BYTES {
                return Err(format!("{kind} glob exceeds {MAX_PATH_GLOB_BYTES} bytes"));
            }
            if pattern.starts_with('!') {
                return Err(format!(
                    "{kind} glob {pattern:?} must not start with !; use the separate exclude list"
                ));
            }
            let override_pattern = if kind == "exclude" {
                format!("!{pattern}")
            } else {
                pattern.clone()
            };
            builder
                .add(&override_pattern)
                .map_err(|error| format!("invalid {kind} glob {pattern:?}: {error}"))?;
        }
    }
    builder
        .build()
        .map_err(|error| format!("could not build path globs: {error}"))
}

// ─────────────────── Fuzzy matching ───────────────────

/// Fewest candidates worth handing to a thread of its own.  Scoring a short
/// path is a few hundred nanoseconds, so splitting a small list costs more in
/// thread setup than it saves.
const FUZZY_CHUNK_MIN: usize = 2_000;

// A literal project-relative path wins even if its name contains fuzzy
// operators. Keep the score above every u32 score returned by Pattern.
const EXACT_FILE_SCORE: i64 = u32::MAX as i64 + 1;

// The worst retained match is at the top of the heap. Borrow each path
// from the cached list: no allocation per hit, even for a one-letter query
// that matches every file in a large project.
type ScoredPath<'a> = (Reverse<i64>, &'a str);

#[derive(Default)]
struct FilePage<'a> {
    best: BinaryHeap<ScoredPath<'a>>,
    total: usize,
}

impl<'a> FilePage<'a> {
    fn keep(&mut self, item: ScoredPath<'a>, max: usize) {
        if self.best.len() < max {
            self.best.push(item);
        } else if let Some(mut worst) = self.best.peek_mut()
            && item < *worst
        {
            *worst = item;
        }
    }

    fn merge(&mut self, other: Self, max: usize) {
        self.total += other.total;
        for item in other.best {
            self.keep(item, max);
        }
    }
}

// In nucleo 0.3.1 Utf32Str::new reuses the original bytes if each
// grapheme *starts* with ASCII. For a decomposed accent (e + U+0301)
// this counts its UTF-8 bytes as extra characters and shifts subsequent
// highlights in Vim. Only use the byte fast path for truly ASCII paths.
fn path_text<'a>(path: &'a str, buf: &'a mut Vec<char>) -> Utf32Str<'a> {
    if path.is_ascii() {
        return Utf32Str::Ascii(path.as_bytes());
    }
    fill_unicode_path(path, buf);
    Utf32Str::Unicode(buf)
}

// Keep the segmenter's stack frame off the ASCII fast path.
#[inline(never)]
fn fill_unicode_path(path: &str, buf: &mut Vec<char>) {
    // Adjacent ASCII bytes always start separate graphemes except for CRLF.
    // Keep CR and one ASCII byte on either side of the non-ASCII span in
    // the segmenter: a combining mark can attach to the preceding letter,
    // and a Unicode prepend character can attach to the following one.
    let bytes = path.as_bytes();
    let boundary = |&b: &u8| !b.is_ascii() || b == b'\r';
    let start = bytes.iter().position(boundary).unwrap().saturating_sub(1);
    let end = (bytes.iter().rposition(boundary).unwrap() + 2).min(bytes.len());
    buf.clear();
    buf.extend(bytes[..start].iter().copied().map(char::from));
    buf.extend(nucleo_matcher::chars::graphemes(&path[start..end]));
    buf.extend(bytes[end..].iter().copied().map(char::from));
}

/// Score one slice of the candidate list.  `None` means the search was
/// cancelled — a superseded keystroke — and nothing downstream should run.
fn score_range<'a>(
    files: &'a [String],
    query: &str,
    pattern: &Pattern,
    max: usize,
    token: &CancellationToken,
) -> Option<FilePage<'a>> {
    let mut matcher = NucleoMatcher::new(Config::DEFAULT);
    let mut buf = Vec::new();
    let mut page = FilePage::default();
    for (index, path) in files.iter().enumerate() {
        if index % 1024 == 0 && token.is_cancelled() {
            return None;
        }
        let score = if path == query {
            EXACT_FILE_SCORE
        } else {
            let haystack = path_text(path, &mut buf);
            let Some(score) = pattern.score(haystack, &mut matcher) else {
                continue;
            };
            i64::from(score)
        };
        page.total += 1;
        page.keep((Reverse(score), path), max);
    }
    Some(page)
}

fn fuzzy_filter(
    files: &[String],
    query: &str,
    max: usize,
    threads: usize,
    token: &CancellationToken,
) -> Option<(Vec<FileItem>, usize)> {
    if token.is_cancelled() {
        return None;
    }
    if query.is_empty() {
        let items = files
            .iter()
            .take(max)
            .map(|p| FileItem {
                path: p.clone(),
                score: 0,
                indices: Vec::new(),
            })
            .collect();
        return Some((items, files.len()));
    }

    let pattern = Pattern::parse(query, CaseMatching::Smart, Normalization::Smart);

    // A hit outside its worker's top max already has max better hits in
    // that slice alone. Merging only the retained pages therefore gives
    // the global top max, with the same score and path tie-breaks.
    let workers = worker_threads(threads).min(files.len().div_ceil(FUZZY_CHUNK_MIN).max(1));
    let page = if workers <= 1 {
        score_range(files, query, &pattern, max, token)?
    } else {
        let chunk = files.len().div_ceil(workers);
        std::thread::scope(|scope| {
            let handles: Vec<_> = files
                .chunks(chunk)
                .map(|part| {
                    let pattern = &pattern;
                    scope.spawn(move || score_range(part, query, pattern, max, token))
                })
                .collect();
            let mut merged = FilePage::default();
            for handle in handles {
                // A panicking scorer is a bug, not a result: propagate it
                // to the request's blocking task instead of dropping a reply.
                let partial = handle.join().unwrap()?;
                if token.is_cancelled() {
                    return None;
                }
                merged.merge(partial, max);
            }
            Some(merged)
        })?
    };

    // Only the surviving page is materialized and needs highlight positions.
    let mut matcher = NucleoMatcher::new(Config::DEFAULT);
    let mut buf = Vec::new();
    let mut idx_buf: Vec<u32> = Vec::new();
    let mut items: Vec<FileItem> = Vec::with_capacity(page.best.len());
    for (Reverse(score), path) in page.best.into_sorted_vec() {
        if token.is_cancelled() {
            return None;
        }
        idx_buf.clear();
        let haystack = path_text(path, &mut buf);
        let indices = if score == EXACT_FILE_SCORE {
            // Same indexing as fuzzy matches, including combining marks.
            (0..haystack.len()).collect()
        } else if pattern
            .indices(haystack, &mut matcher, &mut idx_buf)
            .is_some()
        {
            idx_buf.sort_unstable();
            idx_buf.dedup();
            idx_buf.iter().map(|&i| i as usize).collect()
        } else {
            Vec::new()
        };
        items.push(FileItem {
            path: path.to_owned(),
            score,
            indices,
        });
    }
    Some((items, page.total))
}

// ─────────────────── Grep ───────────────────

#[derive(Clone)]
struct GrepOptions {
    is_regex: bool,
    ignore_case: bool,
    max: usize,
    hidden: bool,
    no_ignore: bool,
    include_globs: Vec<String>,
    exclude_globs: Vec<String>,
    /// Whether the caller wants this walk's file list back, to share with the
    /// file finder's cache.  False is the opt-out (`g:simplefinder_grep_cache
    /// = 0`, and every plugin too old to send the field), and it has to make
    /// the walk *cheaper*: nothing consumes the list on that path, so building
    /// one is pure overhead the option exists to avoid.
    file_cache: bool,
    /// 0 means one worker per core; see worker_threads().
    threads: usize,
}

/// What a grep walk found.
///
/// `total` counts every match the walk saw, not just the ones that fit into
/// `items`, so the panel can say `200/5312 results` instead of an
/// unfalsifiable `200+`.
#[derive(Default)]
struct GrepOutcome {
    items: Vec<GrepItem>,
    total: usize,
    /// False once the scan ceiling stopped the walk; `total` is then a lower
    /// bound and `items` is whatever the walk had reached, so callers must not
    /// present either as complete.
    total_exact: bool,
    /// Every file the walk visited, sorted, when — and only when — the walk ran
    /// to completion.  A grep that had to walk anyway has produced exactly the
    /// list `get_or_walk_files` would have produced, so handing it back lets
    /// the caller warm the shared cache and spare the *next* keystroke its
    /// walk.  `None` after a cached scan (there was no walk) and after a walk
    /// that stopped early (the list would be a partial tree, which must never
    /// be cached as if it were whole).
    walked: Option<Vec<String>>,
}

/// How many matches a single query may scan before the walk gives up counting.
///
/// Counting every match is what makes the reported total honest, but `.` as a
/// regex over a monorepo matches every line of every file, and a user who
/// asked for 200 results does not want to pay for a full read of the tree.
/// The ceiling scales with the request so a deliberately large `max` still
/// gets a proportionate scan, with a floor that keeps ordinary queries — which
/// are nowhere near it — exact and therefore fully deterministic.
const GREP_SCAN_CEILING_FACTOR: usize = 50;
const GREP_SCAN_CEILING_MIN: usize = 10_000;

/// Shortest gap between two streamed repaints.  The walk finds matches far
/// faster than a human can read them, and every batch costs Vim a full panel
/// render, so batching is what makes streaming cheaper than not streaming.
const STREAM_INTERVAL: Duration = Duration::from_millis(80);

/// Where a streaming grep sends a partial result: `(items, total, total_exact)`.
///
/// Every batch is a *snapshot* of the best results so far, never an append.
/// The bounded heap can promote a match found late into the middle of the
/// order, so appending would paint rows in walk order and then reshuffle them
/// under the user at the end; a snapshot only ever refines.  That is also why
/// dropping a batch is harmless — the next one supersedes it — which lets the
/// sink stay non-blocking.
type GrepSink = Arc<dyn Fn(Vec<GrepItem>, usize, bool) + Send + Sync>;

/// One grep in progress: the shared best-of set, the counters, and the
/// per-file work itself.
///
/// A grep can get its candidate files two ways — by walking the tree, or by
/// reading the list a recent walk already produced — and what happens *inside*
/// each file is identical either way.  Keeping that half here means the two
/// strategies cannot drift apart on ordering, on the scan ceiling, or on when
/// a streamed batch goes out.
struct GrepScan {
    /// Cloned per worker: `grep_searcher` wants an owned matcher and a
    /// `Searcher` of its own per thread, and cloning a compiled regex is far
    /// cheaper than compiling it again.
    matcher: grep_regex::RegexMatcher,
    /// Worker threads used to append into a shared Vec in walk-completion
    /// order, and the drain truncated that unordered Vec *before* sorting: the
    /// 200 results a user saw for a common term were a scheduling-dependent
    /// subset that differed between two identical queries, and `<C-q>`
    /// exported whichever one that run happened to produce.  A bounded
    /// max-heap keeps exactly the `max` smallest items under `GrepItem`'s
    /// (path, lnum, col) ordering — the same set a full sort-then-truncate
    /// would have produced — without ever holding more than `max` items.
    best: std::sync::Mutex<BinaryHeap<GrepItem>>,
    total: AtomicUsize,
    ceiling_hit: AtomicBool,
    last_flush: std::sync::Mutex<Instant>,
    stream: Option<GrepSink>,
    max_results: usize,
    ceiling: usize,
}

/// A sparse or absent match can leave the sink silent for an entire file.
/// Check between reads too, including when another worker hits the ceiling.
struct GrepReader<'a, R> {
    inner: R,
    scan: &'a GrepScan,
    token: &'a CancellationToken,
}

impl<R: io::Read> io::Read for GrepReader<'_, R> {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        if !self.scan.running(self.token) {
            // EOF would make the searcher match a partial last line. Abort
            // this file without emitting a match or retrying the read.
            return Err(io::Error::other("grep stopped"));
        }
        self.inner.read(buf)
    }
}

impl GrepScan {
    fn new(
        matcher: grep_regex::RegexMatcher,
        max_results: usize,
        ceiling: usize,
        stream: Option<GrepSink>,
    ) -> Self {
        GrepScan {
            matcher,
            best: std::sync::Mutex::new(BinaryHeap::new()),
            total: AtomicUsize::new(0),
            ceiling_hit: AtomicBool::new(false),
            // Backdated so the very first file with matches paints
            // immediately; the point of streaming is that a cold scan over a
            // monorepo shows something in milliseconds rather than after the
            // last file is read.
            last_flush: std::sync::Mutex::new(
                Instant::now()
                    .checked_sub(STREAM_INTERVAL)
                    .unwrap_or_else(Instant::now),
            ),
            stream,
            max_results,
            ceiling,
        }
    }

    /// True while the scan should keep going.
    fn running(&self, token: &CancellationToken) -> bool {
        !token.is_cancelled() && !self.ceiling_hit.load(Ordering::Relaxed)
    }

    fn hit_ceiling(&self) -> bool {
        self.ceiling_hit.load(Ordering::Relaxed)
    }

    fn matcher_for_worker(&self) -> grep_regex::RegexMatcher {
        self.matcher.clone()
    }

    // Once full, the worst retained path can only improve. If it already
    // sorts before this file, no row in this file can survive. Equal names
    // must still compete on line and column (e.g. lossy path conversion).
    fn may_place(&self, rel: &str) -> bool {
        if self.total.load(Ordering::Relaxed) < self.max_results {
            return true;
        }
        let heap = self.best.lock().unwrap();
        heap.len() < self.max_results || heap.peek().is_some_and(|last| rel <= last.path.as_str())
    }

    /// Search one file and fold its matches into the best-of set.
    ///
    /// `rel` is the path as the panel will show it — relative to the search
    /// root — which is also the first key of the result ordering, so it has to
    /// be derived the same way whether it came from a walk or from the cache.
    fn visit(
        &self,
        searcher: &mut grep_searcher::Searcher,
        matcher: &grep_regex::RegexMatcher,
        path: &std::path::Path,
        rel: &str,
        token: &CancellationToken,
    ) {
        let Ok(file) = std::fs::File::open(path) else {
            return;
        };
        // search_path uses this same streaming decoder for our non-mmap,
        // single-line searcher. Keep BOM, binary and line handling there.
        let reader = GrepReader {
            inner: file,
            scan: self,
            token,
        };
        let mut local_items: Vec<GrepItem> = Vec::new();
        let mut local_total: usize = 0;
        let mut keep = self.max_results;
        let _ = searcher.search_reader(
            matcher,
            reader,
            UTF8(|lnum, line| {
                local_total += 1;
                // Check once, on the first match. Files with no matches
                // never touch the heap, and count-only hits avoid a second
                // regex search, line clipping and path/text allocations.
                if local_total == 1 && !self.may_place(rel) {
                    keep = 0;
                }
                // Matches arrive in ascending line order within one file, so
                // its first `max_results` are the only ones that can survive
                // the global ordering; the rest are only counted.  Reading on
                // past that point is what makes `total` honest, and the file
                // is open either way.
                if local_items.len() < keep {
                    let (col, col_end) = matcher
                        .find(line.as_bytes())
                        .ok()
                        .flatten()
                        .map(|m| (m.start() + 1, m.end() + 1))
                        .unwrap_or((1, 1));
                    let (content, truncated) = grep_line(line);
                    local_items.push(GrepItem {
                        path: rel.to_string(),
                        lnum: lnum as usize,
                        col,
                        col_end,
                        text: if truncated {
                            format!("{content}…")
                        } else {
                            content.to_owned()
                        },
                        spans: Vec::new(),
                        truncated,
                    });
                }
                // One pathological file must not outrun the global ceiling on
                // its own, so bound this scan too.
                Ok(local_total < self.ceiling && self.running(token))
            }),
        );

        if local_total == 0 || token.is_cancelled() {
            return;
        }
        let seen = self.total.fetch_add(local_total, Ordering::Relaxed) + local_total;
        if seen >= self.ceiling {
            self.ceiling_hit.store(true, Ordering::Relaxed);
        }

        if !local_items.is_empty() {
            let mut heap = self.best.lock().unwrap();
            for item in local_items {
                if heap.len() < self.max_results {
                    heap.push(item);
                } else if let Some(mut worst) = heap.peek_mut() {
                    // Workers may have improved the cutoff since may_place.
                    // Later matches from this file cannot rank any higher.
                    if item >= *worst {
                        break;
                    }
                    *worst = item;
                }
            }
        }

        // Even count-only files can advance the displayed total.
        // Repaint at most every STREAM_INTERVAL.  `last_flush` is taken before
        // `best` here and never the other way round, so the two locks cannot
        // deadlock against each other.
        let Some(sink) = &self.stream else {
            return;
        };
        let snapshot = {
            let mut last = self.last_flush.lock().unwrap();
            if last.elapsed() < STREAM_INTERVAL {
                None
            } else {
                *last = Instant::now();
                Some(self.best.lock().unwrap().clone().into_sorted_vec())
            }
        };
        if let Some(mut items) = snapshot {
            for item in &mut items {
                if token.is_cancelled() {
                    return;
                }
                item.fill_spans(matcher);
            }
            sink(
                items,
                self.total.load(Ordering::Relaxed),
                !self.ceiling_hit.load(Ordering::Relaxed),
            );
        }
    }

    /// Skip sorting and span generation for a superseded query. Its
    /// caller discards the response and must not publish a partial walk.
    fn finish(&self, token: &CancellationToken, walked: Option<Vec<String>>) -> GrepOutcome {
        if token.is_cancelled() {
            return GrepOutcome::default();
        }
        let heap = std::mem::take(&mut *self.best.lock().unwrap());
        // Only enumerate matches on retained rows, outside the heap lock.
        // Counting a broad query across a large tree stays one hit per line.
        let mut items = heap.into_sorted_vec();
        for item in &mut items {
            if token.is_cancelled() {
                return GrepOutcome::default();
            }
            item.fill_spans(&self.matcher);
        }
        GrepOutcome {
            items,
            total: self.total.load(Ordering::Relaxed),
            total_exact: !self.ceiling_hit.load(Ordering::Relaxed),
            walked,
        }
    }
}

/// Grep by walking the tree, returning every file the walk saw.
///
/// The returned list is `None` unless the caller asked for it and the walk ran
/// to completion.  Once grep reaches its ceiling, a cache-producing walk keeps
/// collecting paths without scanning them: the complete, sorted list gives the
/// deterministic fallback below its canonical order.  The caller still does
/// not publish that list after a truncated grep, preserving the rule that only
/// an exact request warms the shared cache.
fn grep_by_walk(
    scan: &Arc<GrepScan>,
    root_path: &std::path::Path,
    options: &GrepOptions,
    token: &CancellationToken,
) -> Result<Option<Vec<String>>, String> {
    let overrides =
        build_path_overrides(root_path, &options.include_globs, &options.exclude_globs)?;
    let mut builder = WalkBuilder::new(root_path);
    builder
        .hidden(!options.hidden)
        .threads(worker_threads(options.threads))
        .overrides(overrides);
    if options.no_ignore {
        builder
            .ignore(false)
            .git_ignore(false)
            .git_global(false)
            .git_exclude(false);
    }

    // A channel rather than a shared Vec behind a mutex: this fires for every
    // file in the tree, including the great majority with no match at all,
    // which used to touch no lock whatsoever.
    //
    // And no channel at all when the caller did not ask for the list: with
    // `file_cache` off nobody reads it, so sending, buffering and sorting one
    // String per file in the tree would make the documented escape hatch
    // strictly more expensive than the behaviour it restores.
    let (file_tx, file_rx) = if options.file_cache {
        let (tx, rx) = std::sync::mpsc::channel::<String>();
        (Some(tx), Some(rx))
    } else {
        (None, None)
    };
    builder.build_parallel().run(|| {
        let matcher = scan.matcher_for_worker();
        let scan = Arc::clone(scan);
        let root_path = root_path.to_path_buf();
        let file_tx = file_tx.clone();
        let token = token.clone();
        let mut searcher = new_searcher();

        Box::new(move |entry| {
            let should_scan = scan.running(&token);
            // Without a receiver there is no reason to finish the walk after
            // grep reached its ceiling.  With one, keep collecting the whole
            // candidate set but stop opening files for this discarded first
            // pass; the deterministic replay needs the stable path order.
            if !should_scan && (token.is_cancelled() || file_tx.is_none()) {
                return ignore::WalkState::Quit;
            }
            let entry = match entry {
                Ok(e) => e,
                Err(_) => return ignore::WalkState::Continue,
            };
            if !entry.file_type().is_some_and(|ft| ft.is_file()) {
                return ignore::WalkState::Continue;
            }
            let path = entry.path().to_path_buf();
            let rel = path
                .strip_prefix(&root_path)
                .unwrap_or(&path)
                .to_string_lossy()
                .into_owned();
            if should_scan {
                scan.visit(&mut searcher, &matcher, &path, &rel, &token);
            }
            if let Some(file_tx) = &file_tx {
                let _ = file_tx.send(rel);
            }
            ignore::WalkState::Continue
        })
    });
    drop(file_tx);

    let Some(file_rx) = file_rx else {
        return Ok(None);
    };
    let mut walked: Vec<String> = file_rx.into_iter().collect();
    if token.is_cancelled() {
        return Ok(None);
    }
    // Sorted, because this is handed to the same cache the file finder reads
    // and that list is ordered.
    walked.sort();
    Ok(Some(walked))
}

/// Collect the canonical candidate list for a ceiling-tripped grep that opted
/// out of the shared cache.  This second walk is deliberately rare: ordinary
/// queries keep the original fused walk-and-scan fast path, while a broad
/// query pays for determinism only after the bounded first pass proves it is
/// needed.
fn collect_grep_files(
    root_path: &std::path::Path,
    options: &GrepOptions,
    token: &CancellationToken,
) -> Result<Option<Vec<String>>, String> {
    let overrides =
        build_path_overrides(root_path, &options.include_globs, &options.exclude_globs)?;
    let mut builder = WalkBuilder::new(root_path);
    builder
        .hidden(!options.hidden)
        .threads(worker_threads(options.threads))
        .overrides(overrides);
    if options.no_ignore {
        builder
            .ignore(false)
            .git_ignore(false)
            .git_global(false)
            .git_exclude(false);
    }

    let (file_tx, file_rx) = std::sync::mpsc::channel::<String>();
    builder.build_parallel().run(|| {
        let file_tx = file_tx.clone();
        let root_path = root_path.to_path_buf();
        let token = token.clone();
        Box::new(move |entry| {
            if token.is_cancelled() {
                return ignore::WalkState::Quit;
            }
            let entry = match entry {
                Ok(entry) => entry,
                Err(_) => return ignore::WalkState::Continue,
            };
            if !entry.file_type().is_some_and(|kind| kind.is_file()) {
                return ignore::WalkState::Continue;
            }
            if let Ok(relative) = entry.path().strip_prefix(&root_path) {
                let _ = file_tx.send(relative.to_string_lossy().into_owned());
            }
            ignore::WalkState::Continue
        })
    });
    drop(file_tx);

    if token.is_cancelled() {
        return Ok(None);
    }
    let mut files: Vec<String> = file_rx.into_iter().collect();
    files.sort();
    Ok(Some(files))
}

/// Grep the files a recent walk already found.
///
/// Interactive grep sends one request per keystroke, and each of those used to
/// re-walk the whole tree — re-reading every .gitignore and stat-ing every
/// directory — before it could read a single file.  When the shared cache
/// still holds a list built with these exact walk options, the tree is already
/// known and only the reading is left.
fn grep_by_list(
    scan: &GrepScan,
    root_path: &std::path::Path,
    files: &[String],
    threads: usize,
    token: &CancellationToken,
) {
    let workers = worker_threads(threads).min(files.len()).max(1);
    let chunk = files.len().div_ceil(workers).max(1);
    std::thread::scope(|scope| {
        for part in files.chunks(chunk) {
            scope.spawn(move || {
                let matcher = scan.matcher_for_worker();
                let mut searcher = new_searcher();
                for rel in part {
                    if !scan.running(token) {
                        return;
                    }
                    scan.visit(&mut searcher, &matcher, &root_path.join(rel), rel, token);
                }
            });
        }
    });
}

/// Replay a ceiling-tripped query over the canonical path order.  The fast
/// parallel pass is intentionally retained for every ordinary query; only a
/// broad query reaches this single-worker path, which makes the exact prefix
/// covered by the ceiling independent of walk and worker scheduling.
fn grep_by_list_in_order(
    matcher: grep_regex::RegexMatcher,
    root_path: &std::path::Path,
    files: &[String],
    max_results: usize,
    ceiling: usize,
    token: &CancellationToken,
) -> GrepOutcome {
    let scan = GrepScan::new(matcher, max_results, ceiling, None);
    let matcher = scan.matcher_for_worker();
    let mut searcher = new_searcher();
    for rel in files {
        if !scan.running(token) {
            break;
        }
        scan.visit(&mut searcher, &matcher, &root_path.join(rel), rel, token);
    }
    scan.finish(token, None)
}

fn new_searcher() -> grep_searcher::Searcher {
    SearcherBuilder::new()
        .binary_detection(BinaryDetection::quit(b'\x00'))
        .build()
}

#[cfg(test)]
fn handle_grep_sync(
    root: &str,
    pattern: &str,
    options: GrepOptions,
    cached: Option<Arc<Vec<String>>>,
    stream: Option<GrepSink>,
    token: &CancellationToken,
) -> Result<GrepOutcome, String> {
    handle_grep_at(
        &validate_root(root)?,
        pattern,
        options,
        cached,
        stream,
        token,
    )
}

fn handle_grep_at(
    root_path: &Path,
    pattern: &str,
    options: GrepOptions,
    cached: Option<Arc<Vec<String>>>,
    stream: Option<GrepSink>,
    token: &CancellationToken,
) -> Result<GrepOutcome, String> {
    let expression = if options.is_regex {
        pattern.to_string()
    } else {
        regex_syntax::escape(pattern)
    };
    let matcher = grep_regex::RegexMatcherBuilder::new()
        .case_insensitive(options.ignore_case)
        .build(&expression)
        .map_err(|e| e.to_string())?;

    let max_results = options.max.max(1);
    let ceiling = max_results
        .saturating_mul(GREP_SCAN_CEILING_FACTOR)
        .max(GREP_SCAN_CEILING_MIN);
    let scan = Arc::new(GrepScan::new(matcher, max_results, ceiling, stream));

    let mut walked = match cached.as_ref() {
        Some(files) => {
            grep_by_list(&scan, root_path, files, options.threads, token);
            None
        }
        None => grep_by_walk(&scan, root_path, &options, token)?,
    };

    // Completion-order accounting is ideal for the common exact case, but
    // once the ceiling stops a parallel scan it makes the covered file set a
    // scheduling accident.  Replay only that rare case over the globally
    // sorted candidate list.  The replay is bounded by the same ceiling and
    // has no stream sink, so the final result deterministically replaces any
    // provisional batches from the fast pass.
    if scan.hit_ceiling() && !token.is_cancelled() {
        // With one cached chunk, the first pass itself followed the
        // canonical order. Reopening the files cannot improve the prefix.
        if let Some(files) = cached.as_ref()
            && (files.len() == 1 || worker_threads(options.threads) == 1)
        {
            return Ok(scan.finish(token, None));
        }
        // All three walk paths already sort before sharing their lists.
        // Borrow the canonical slice even for a warm, very large project.
        if cached.is_none() && walked.is_none() {
            walked = collect_grep_files(root_path, &options, token)?;
        }
        if let Some(files) = cached.as_deref().or(walked.as_ref()) {
            debug_assert!(files.is_sorted());
            return Ok(grep_by_list_in_order(
                scan.matcher_for_worker(),
                root_path,
                files,
                max_results,
                ceiling,
                token,
            ));
        }
    }

    // A ceiling-tripped walk may have completed its candidate list solely for
    // the replay above.  Never publish it as a cache entry for an inexact
    // request; exact walks preserve the existing cache-warming behaviour.
    if scan.hit_ceiling() {
        walked = None;
    }

    Ok(scan.finish(token, walked))
}

// ─────────────────── stdout writer ───────────────────

#[derive(Clone)]
struct EventTx {
    sender: tokio::sync::mpsc::Sender<String>,
    stalled: Arc<AtomicBool>,
}

impl EventTx {
    fn new(sender: tokio::sync::mpsc::Sender<String>) -> Self {
        Self {
            sender,
            stalled: Arc::new(AtomicBool::new(false)),
        }
    }

    fn is_stalled(&self) -> bool {
        self.stalled.load(Ordering::Acquire)
    }
}

async fn send_event(tx: &EventTx, evt: &Event) {
    if tx.is_stalled() {
        return;
    }
    if let Ok(line) = serde_json::to_string(evt) {
        match tokio::time::timeout(Duration::from_secs(2), tx.sender.send(line)).await {
            Ok(Ok(())) => {}
            Ok(Err(_)) | Err(_) => tx.stalled.store(true, Ordering::Release),
        }
    }
}

// Reserve outside the cache lock. Then check the generation and enqueue
// synchronously under it, so an old result cannot cross an invalidation ACK.
async fn send_search_event(
    tx: &EventTx,
    event: &Event,
    cache: &FileCache,
    root: &TrackedRoot,
    token: &CancellationToken,
) {
    if tx.is_stalled() || !root.epoch.is_current() || token.is_cancelled() {
        return;
    }
    let Ok(line) = serde_json::to_string(event) else {
        return;
    };
    let permit = tokio::time::timeout(Duration::from_secs(2), tx.sender.reserve()).await;
    let _state = cache.read().await;
    if !root.epoch.is_current() || token.is_cancelled() {
        return;
    }
    match permit {
        Ok(Ok(permit)) => permit.send(line),
        Ok(Err(_)) | Err(_) => tx.stalled.store(true, Ordering::Release),
    }
}

/// A request may contain 256 path globs of 4096 raw bytes each. JSON can expand
/// every control byte to six ASCII bytes (`\u00xx`), so the glob fields alone
/// can legitimately exceed six MiB. Eight MiB admits that documented field
/// maximum plus request metadata while still bounding an unterminated line.
const MAX_REQUEST_LINE_BYTES: usize = 8 * 1024 * 1024;

// ─────────────────── Main ───────────────────

const USAGE: &str = "\
Usage: jvide-daemon simplefinder [OPTION]

With no arguments the daemon serves newline-delimited JSON requests on stdin
and writes replies to stdout.  This mode is useful for testing a single service.

Options:
  -V, --version    print the version and exit
  -h, --help       print this help and exit
      --self-test  run one request through the daemon in-process and exit
";

/// Drives a real request through [`serve`] over in-memory pipes.
///
/// The installer needs to know that the binary it just built actually works,
/// and a version string only proves the file is not corrupt.  This exercises
/// the parse -> dispatch -> reply path that every request takes.  It used to
/// build its own `Event::Pong` and then check that against the constant it had
/// just put in it, which is a serde round-trip test wearing an installer gate's
/// name: the ping handler could have announced any protocol at all and this
/// still printed `ok`.
async fn self_test() -> Result<(), String> {
    use tokio::io::AsyncReadExt;

    let request = format!("{}\n", serde_json::json!({"id": 1, "type": "ping"}));

    // `run` spawns its writer task, so the sink has to be owned and 'static --
    // a borrowed Vec will not do.  A duplex pipe gives an owned write half;
    // run drops it on the way out, which is what ends the read below.
    let (mut client, server) = tokio::io::duplex(64 * 1024);
    serve(request.as_bytes(), server)
        .await
        .map_err(|error| format!("daemon loop failed: {error}"))?;

    let mut reply = String::new();
    client
        .read_to_string(&mut reply)
        .await
        .map_err(|error| format!("could not read the reply: {error}"))?;
    let first = reply
        .lines()
        .next()
        .ok_or_else(|| "daemon produced no reply".to_string())?;
    let parsed: serde_json::Value =
        serde_json::from_str(first).map_err(|error| format!("reply was not JSON: {error}"))?;

    match parsed
        .get("protocol_version")
        .and_then(serde_json::Value::as_u64)
    {
        Some(version) if version == u64::from(PROTOCOL_VERSION) => Ok(()),
        Some(version) => Err(format!(
            "daemon announced protocol {version}, this build is {PROTOCOL_VERSION}"
        )),
        None => Err(format!("reply carried no protocol version: {first}")),
    }
}

pub fn cli() -> std::process::ExitCode {
    jvide_io::run_cli(run_cli())
}

async fn run_cli() -> std::process::ExitCode {
    let args: Vec<String> = std::env::args().skip(2).collect();
    match args.first().map(String::as_str) {
        None => match serve(tokio::io::stdin(), tokio::io::stdout()).await {
            Ok(()) => std::process::ExitCode::SUCCESS,
            Err(error) => {
                eprintln!("simplefinder-daemon: {error}");
                std::process::ExitCode::FAILURE
            }
        },
        Some("--version" | "-V") => {
            println!("simplefinder-daemon {}", env!("CARGO_PKG_VERSION"));
            std::process::ExitCode::SUCCESS
        }
        Some("--help" | "-h") => {
            println!(
                "simplefinder-daemon {}\n\n{USAGE}",
                env!("CARGO_PKG_VERSION")
            );
            std::process::ExitCode::SUCCESS
        }
        Some("--self-test") => match self_test().await {
            Ok(()) => {
                println!("ok");
                std::process::ExitCode::SUCCESS
            }
            Err(message) => {
                eprintln!("self-test failed: {message}");
                std::process::ExitCode::FAILURE
            }
        },
        Some(other) => {
            eprintln!("unknown argument: {other}\n\n{USAGE}");
            std::process::ExitCode::from(2)
        }
    }
}

type CancelMap = Arc<RwLock<HashMap<u64, Arc<CancellationToken>>>>;

/// Register one live request. Reusing an id supersedes and cancels its former
/// owner; the old worker may still be unwinding, so retirement below must use
/// identity rather than blindly removing whichever token now owns the id.
async fn register_request(cancels: &CancelMap, id: u64) -> Arc<CancellationToken> {
    let token = Arc::new(CancellationToken::new());
    if let Some(previous) = cancels.write().await.insert(id, token.clone()) {
        previous.cancel();
    }
    token
}

async fn cancel_request(cancels: &CancelMap, id: u64) {
    if let Some(token) = cancels.read().await.get(&id) {
        token.cancel();
    }
}

async fn retire_request(cancels: &CancelMap, id: u64, token: &Arc<CancellationToken>) {
    let mut map = cancels.write().await;
    if map
        .get(&id)
        .is_some_and(|current| Arc::ptr_eq(current, token))
    {
        map.remove(&id);
    }
}

async fn process_requests<R>(input: R, out_tx: EventTx) -> std::io::Result<()>
where
    R: AsyncRead + Unpin,
{
    let mut input = BufReader::new(input);

    let mut request_tasks = tokio::task::JoinSet::new();

    let cancels: CancelMap = Arc::new(RwLock::new(HashMap::new()));

    let file_cache: FileCache = Arc::new(RwLock::new(CacheState::default()));

    loop {
        if out_tx.is_stalled() {
            break;
        }
        let Some(line) = read_request_line(&mut input, MAX_REQUEST_LINE_BYTES).await? else {
            break;
        };
        while let Some(result) = request_tasks.try_join_next() {
            if let Err(error) = result {
                eprintln!("simplefinder-daemon: request task failed: {error}");
            }
        }
        let line = match line {
            Ok(line) => line,
            Err(message) => {
                send_event(&out_tx, &Event::Error { id: 0, message }).await;
                continue;
            }
        };
        if line.trim().is_empty() {
            continue;
        }
        let req = match serde_json::from_str::<Request>(&line) {
            Ok(r) => r,
            Err(e) => {
                send_event(
                    &out_tx,
                    &Event::Error {
                        id: 0,
                        message: format!("invalid request: {e}"),
                    },
                )
                .await;
                continue;
            }
        };

        match req {
            Request::Ping { id } => {
                send_event(
                    &out_tx,
                    &Event::Pong {
                        id,
                        protocol_version: PROTOCOL_VERSION,
                        version: env!("CARGO_PKG_VERSION"),
                        capabilities: capabilities(),
                    },
                )
                .await;
            }
            Request::InvalidateFiles { id, paths } => match mutation_paths(&paths) {
                Ok(paths) => {
                    invalidate_file_cache(&file_cache, &paths).await;
                    send_event(&out_tx, &Event::FilesInvalidated { id }).await;
                }
                Err(message) => {
                    send_event(
                        &out_tx,
                        &Event::Error {
                            id,
                            message: message.into(),
                        },
                    )
                    .await
                }
            },
            Request::Cancel { id } => {
                cancel_request(&cancels, id).await;
            }
            Request::Files {
                id,
                root,
                query,
                max,
                hidden,
                no_ignore,
                include_globs,
                exclude_globs,
                threads,
            } => {
                let tx = out_tx.clone();
                let cancels = cancels.clone();
                let cache = file_cache.clone();
                let token = register_request(&cancels, id).await;

                request_tasks.spawn(async move {
                    let started = Instant::now();
                    let root = match begin_file_search(&cache, &root).await {
                        Ok(root) => root,
                        Err(message) => {
                            send_event(&tx, &Event::Error { id, message }).await;
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                    };
                    let files = match get_or_walk_files(
                        &cache,
                        &root,
                        &WalkOptions {
                            hidden,
                            no_ignore,
                            include_globs: &include_globs,
                            exclude_globs: &exclude_globs,
                            threads,
                        },
                        &token,
                    )
                    .await
                    {
                        Ok(Some(f)) => f,
                        Ok(None) => {
                            // Cancelled during walk
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                        Err(message) => {
                            send_search_event(
                                &tx,
                                &Event::Error { id, message },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                    };

                    if token.is_cancelled() {
                        retire_request(&cancels, id, &token).await;
                        return;
                    }

                    let max = max.min(5_000);
                    let token_clone = token.clone();
                    let result = tokio::task::spawn_blocking(move || {
                        fuzzy_filter(&files, &query, max, threads, &token_clone)
                    })
                    .await;
                    let (items, total) = match result {
                        Ok(Some(result)) => result,
                        Ok(None) => {
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                        Err(e) => {
                            send_search_event(
                                &tx,
                                &Event::Error {
                                    id,
                                    message: format!("fuzzy match failed: {e}"),
                                },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                    };
                    if token.is_cancelled() {
                        retire_request(&cancels, id, &token).await;
                        return;
                    }
                    let capped = total > items.len();
                    send_search_event(
                        &tx,
                        &Event::FilesResult {
                            id,
                            items,
                            done: true,
                            total,
                            capped,
                            elapsed_ms: started.elapsed().as_millis(),
                        },
                        &cache,
                        &root,
                        &token,
                    )
                    .await;

                    retire_request(&cancels, id, &token).await;
                });
            }
            Request::Grep {
                id,
                root,
                pattern,
                regex,
                ignore_case,
                max,
                hidden,
                no_ignore,
                include_globs,
                exclude_globs,
                stream,
                file_cache: use_file_cache,
                threads,
            } => {
                let tx = out_tx.clone();
                let cancels = cancels.clone();
                let cache = file_cache.clone();
                let token = register_request(&cancels, id).await;

                request_tasks.spawn(async move {
                    let started = Instant::now();
                    let root = match begin_file_search(&cache, &root).await {
                        Ok(root) => root,
                        Err(message) => {
                            send_event(&tx, &Event::Error { id, message }).await;
                            retire_request(&cancels, id, &token).await;
                            return;
                        }
                    };
                    let token_clone = token.clone();
                    let max = max.min(5_000);
                    // Partial batches are best-effort: each one supersedes the
                    // last, so `try_send` may drop one when Vim is behind
                    // without losing anything.  Only the final `done: true`
                    // reply below is sent with backpressure, because it is the
                    // one the panel is not allowed to miss.
                    let sink: Option<GrepSink> = stream.then(|| {
                        let tx = tx.clone();
                        let stream_token = token.clone();
                        let stream_epoch = root.epoch.clone();
                        let stream_cache = cache.clone();
                        Arc::new(
                            move |items: Vec<GrepItem>, total: usize, total_exact: bool| {
                                let event = Event::GrepResult {
                                    id,
                                    done: false,
                                    total,
                                    capped: total > items.len(),
                                    total_exact,
                                    elapsed_ms: started.elapsed().as_millis(),
                                    items,
                                };
                                if let Ok(line) = serde_json::to_string(&event)
                                    && let Ok(_state) = stream_cache.try_read()
                                    && stream_epoch.is_current()
                                    && !stream_token.is_cancelled()
                                {
                                    let _ = tx.sender.try_send(line);
                                }
                            },
                        ) as GrepSink
                    });
                    // Interactive grep sends one request per keystroke and each
                    // used to re-walk the tree before reading a single file.
                    // The walk options are the file finder's, so a warm entry
                    // here is the same list a `files` request would serve.
                    let walk_options = WalkOptions {
                        hidden,
                        no_ignore,
                        include_globs: &include_globs,
                        exclude_globs: &exclude_globs,
                        threads,
                    };
                    // Keep the key across the scan so publishing needs no
                    // extra copy of the glob lists or second serialization.
                    let cache_key = if use_file_cache {
                        walk_cache_key(&root.path, &walk_options).ok()
                    } else {
                        None
                    };
                    let cached = match &cache_key {
                        Some(key) => cached_files(&cache, &root, key).await,
                        None => None,
                    };
                    let grep_root = root.path.clone();
                    let result = tokio::task::spawn_blocking(move || {
                        handle_grep_at(
                            &grep_root,
                            &pattern,
                            GrepOptions {
                                is_regex: regex,
                                ignore_case,
                                max,
                                hidden,
                                no_ignore,
                                include_globs,
                                exclude_globs,
                                file_cache: use_file_cache,
                                threads,
                            },
                            cached,
                            sink,
                            &token_clone,
                        )
                    })
                    .await;

                    if token.is_cancelled() {
                        retire_request(&cancels, id, &token).await;
                        return;
                    }

                    match result {
                        Ok(Ok(mut outcome)) => {
                            // A grep that had to walk has produced exactly the
                            // list the file finder walks for, so publish it and
                            // spare the next keystroke its own walk.  `walked`
                            // is None unless this request asked for the shared
                            // cache and the walk ran to completion.
                            if let (Some(walked), Some(key)) = (outcome.walked.take(), cache_key) {
                                publish_files(&cache, &root, key, Arc::new(walked), &token).await;
                            }
                            let capped = outcome.total > outcome.items.len();
                            send_search_event(
                                &tx,
                                &Event::GrepResult {
                                    id,
                                    items: outcome.items,
                                    done: true,
                                    total: outcome.total,
                                    capped,
                                    total_exact: outcome.total_exact,
                                    elapsed_ms: started.elapsed().as_millis(),
                                },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                        }
                        Ok(Err(msg)) => {
                            send_search_event(
                                &tx,
                                &Event::Error { id, message: msg },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                        }
                        Err(e) => {
                            send_search_event(
                                &tx,
                                &Event::Error {
                                    id,
                                    message: format!("task failed: {e}"),
                                },
                                &cache,
                                &root,
                                &token,
                            )
                            .await;
                        }
                    }

                    retire_request(&cancels, id, &token).await;
                });
            }
        }
    }

    // Closing stdin means no more requests, not that replies already accepted
    // may be discarded.  Drain them, but keep shutdown bounded: a wedged
    // filesystem worker or a client that stopped reading stdout must not keep
    // a piped daemon alive forever.
    let drained = tokio::time::timeout(std::time::Duration::from_secs(5), async {
        while let Some(result) = request_tasks.join_next().await {
            if let Err(error) = result {
                eprintln!("simplefinder-daemon: request task failed during drain: {error}");
            }
        }
    })
    .await;
    if drained.is_err() {
        for token in cancels.read().await.values() {
            token.cancel();
        }
        request_tasks.abort_all();
        while request_tasks.join_next().await.is_some() {}
    }
    drop(out_tx);
    Ok(())
}

/// Handle a single logical JVide session over any pair of streams.
pub async fn serve<R, W>(input: R, output: W) -> std::io::Result<()>
where
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin + Send + 'static,
{
    let (sender, out_rx) = tokio::sync::mpsc::channel::<String>(4096);
    let out_tx = EventTx::new(sender);
    let writer = EventWriter::start(output, out_rx);
    let result = process_requests(input, out_tx).await;
    let written = writer.finish().await;
    result?;
    written
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, time::SystemTime};
    use tokio::io::AsyncWriteExt;

    /// `--self-test` used to build its own `Event::Pong` from
    /// `PROTOCOL_VERSION` and then assert the result carried
    /// `PROTOCOL_VERSION`, so its mismatch arm was unreachable and the real
    /// ping handler -- a second, separate `Event::Pong` -- was never touched.
    /// Change that handler to announce anything but this build's protocol and
    /// this fails, which is the whole point of the gate.
    #[tokio::test]
    async fn self_test_drives_the_real_ping_handler() {
        self_test()
            .await
            .expect("--self-test must pass on a coherent build");
    }

    #[tokio::test]
    async fn ping_handler_announces_this_builds_protocol() {
        use tokio::io::AsyncReadExt;

        let (mut request_writer, request_reader) = tokio::io::duplex(4096);
        let (response_writer, mut response_reader) = tokio::io::duplex(64 * 1024);
        let runner = tokio::spawn(serve(request_reader, response_writer));

        request_writer
            .write_all(b"{\"type\":\"ping\",\"id\":11}\n")
            .await
            .unwrap();
        request_writer.shutdown().await.unwrap();

        let mut response = String::new();
        response_reader.read_to_string(&mut response).await.unwrap();
        runner.await.unwrap().unwrap();

        let event: serde_json::Value = serde_json::from_str(response.trim()).unwrap();
        assert_eq!(event["type"], "pong");
        assert_eq!(event["id"], 11);
        assert_eq!(
            event["protocol_version"],
            serde_json::json!(u64::from(PROTOCOL_VERSION)),
            "the handshake the Vim side gates its features on"
        );
        assert_eq!(event["version"], env!("CARGO_PKG_VERSION"));
    }

    #[tokio::test]
    async fn reused_request_id_keeps_the_new_cancel_owner() {
        let cancels: CancelMap = Arc::new(RwLock::new(HashMap::new()));
        let first = register_request(&cancels, 7).await;
        let second = register_request(&cancels, 7).await;

        assert!(
            first.is_cancelled(),
            "a reused id supersedes the old worker"
        );
        assert!(!second.is_cancelled());

        // The old worker commonly reaches its cleanup after the replacement
        // was registered. It must not remove the replacement's token.
        retire_request(&cancels, 7, &first).await;
        assert!(
            cancels
                .read()
                .await
                .get(&7)
                .is_some_and(|current| Arc::ptr_eq(current, &second))
        );

        cancel_request(&cancels, 7).await;
        assert!(second.is_cancelled());
        retire_request(&cancels, 7, &second).await;
        assert!(cancels.read().await.is_empty());
    }

    #[tokio::test]
    async fn bounded_request_reader_recovers_at_the_next_record() {
        let input = b"0123456789\n{\"type\":\"ping\",\"id\":7}\r\n";
        let mut reader = BufReader::new(&input[..]);

        let oversized = read_request_line(&mut reader, 8)
            .await
            .unwrap()
            .unwrap()
            .unwrap_err();
        assert_eq!(oversized, "request line exceeds 8 bytes");

        let next = read_request_line(&mut reader, 64)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(next, r#"{"type":"ping","id":7}"#);
        assert!(read_request_line(&mut reader, 64).await.unwrap().is_none());

        let mut exact_crlf = BufReader::new(&b"12345678\r\n"[..]);
        assert_eq!(
            read_request_line(&mut exact_crlf, 8)
                .await
                .unwrap()
                .unwrap()
                .unwrap(),
            "12345678"
        );
    }

    #[tokio::test]
    async fn request_reader_admits_worst_case_escaped_path_globs() {
        let glob = "\u{1}".repeat(MAX_PATH_GLOB_BYTES);
        let line = serde_json::to_string(&serde_json::json!({
            "type": "files",
            "id": 9,
            "root": "/tmp",
            "include_globs": vec![glob; MAX_PATH_GLOBS],
        }))
        .unwrap();
        assert!(line.len() > 4 * 1024 * 1024);
        assert!(line.len() <= MAX_REQUEST_LINE_BYTES);

        let mut input = line.into_bytes();
        input.push(b'\n');
        let mut reader = BufReader::new(input.as_slice());
        assert!(
            read_request_line(&mut reader, MAX_REQUEST_LINE_BYTES)
                .await
                .unwrap()
                .unwrap()
                .is_ok()
        );
    }

    fn temp_project() -> PathBuf {
        let unique = SystemTime::now()
            .duration_since(SystemTime::UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let path = std::env::temp_dir().join(format!("simplefinder-test-{unique}"));
        fs::create_dir_all(&path).unwrap();
        path
    }

    /// Scoring is split across threads, so the merge has to reproduce exactly
    /// what one thread would have produced: same survivors, same order, same
    /// total, same highlight positions.  A chunk boundary in the wrong place,
    /// or a merge that lets thread completion order leak into the ranking,
    /// shows up here as a different list.
    #[test]
    fn parallel_scoring_ranks_exactly_as_one_thread_would() {
        // Comfortably more candidates than FUZZY_CHUNK_MIN, so the parallel
        // path actually splits, with scores that genuinely differ: the query
        // matches contiguously in some paths and scattered in others.
        let mut files: Vec<String> = (0..9_000)
            .map(|n| format!("crates/pkg{n:04}/src/needle_target.rs"))
            .collect();
        files.extend((0..3_000).map(|n| format!("vendor/n{n:04}/e/e/d/l/e/other.rs")));
        files.extend((0..2_000).map(|n| format!("docs/unrelated{n:04}.md")));
        files.sort();

        let token = CancellationToken::new();
        let (single, single_total) = fuzzy_filter(&files, "needle", 200, 1, &token).unwrap();
        for threads in [2, 4, 13] {
            let (many, total) = fuzzy_filter(&files, "needle", 200, threads, &token).unwrap();
            assert_eq!(total, single_total, "{threads} threads changed the total");
            assert_eq!(
                many.iter().map(|i| &i.path).collect::<Vec<_>>(),
                single.iter().map(|i| &i.path).collect::<Vec<_>>(),
                "{threads} threads changed the ranking"
            );
            assert_eq!(
                many.iter().map(|i| &i.indices).collect::<Vec<_>>(),
                single.iter().map(|i| &i.indices).collect::<Vec<_>>(),
                "{threads} threads changed the highlight positions"
            );
        }
        assert_eq!(single.len(), 200, "the cap still applies");
    }

    /// An explicit thread count is honoured, and a nonsensical one cannot turn
    /// into thousands of threads or none at all.
    #[test]
    fn worker_threads_are_clamped() {
        assert_eq!(worker_threads(1), 1);
        assert_eq!(worker_threads(7), 7);
        assert_eq!(worker_threads(usize::MAX), 64);
        assert!(worker_threads(0) >= 1);
    }

    #[test]
    fn literal_path_outranks_fuzzy_operators_before_truncation() {
        let query = "目录:1/中 文 !ignore.rs";
        let mut files: Vec<String> = (0..5_000).map(|n| format!("目录:1/中 文{n}.rs")).collect();
        files.push(query.to_owned());
        for threads in [1, 4] {
            let token = CancellationToken::new();
            let (items, total) = fuzzy_filter(&files, query, 1, threads, &token).unwrap();
            assert_eq!(total, files.len());
            assert_eq!(items.len(), 1);
            assert_eq!(items[0].path, query);
            assert_eq!(
                items[0].indices,
                (0..query.chars().count()).collect::<Vec<_>>()
            );
        }
    }

    #[test]
    fn fuzzy_filter_is_ranked_and_deterministic() {
        let files = vec![
            "src/simple_finder.rs".to_string(),
            "docs/finder.md".to_string(),
            "src/other.rs".to_string(),
        ];
        let token = CancellationToken::new();
        let (items, total) = fuzzy_filter(&files, "finder", 10, 0, &token).unwrap();

        assert_eq!(total, 2);
        assert_eq!(items.len(), 2);
        assert!(items[0].score >= items[1].score);
        assert!(items.iter().all(|item| item.path.contains("finder")));
        // Highlight indices point at the matched chars in each path.
        for item in &items {
            assert!(!item.indices.is_empty());
            let chars: Vec<char> = item.path.chars().collect();
            let matched: String = item.indices.iter().map(|&i| chars[i]).collect();
            assert_eq!(matched.to_lowercase(), "finder");
        }
    }

    #[test]
    fn path_text_preserves_graphemes_at_ascii_boundaries() {
        let mut buf = Vec::new();
        let ascii = "src/\r\n/finder.rs";
        assert_eq!(
            path_text(ascii, &mut buf),
            Utf32Str::Ascii(ascii.as_bytes())
        );

        // A Unicode span can start or end in the middle of a grapheme.
        // Compare with segmenting the entire path, including CRLF in
        // otherwise ASCII directories and filenames.
        for prefix in ["", "a", "src/cafe", "src/\r\n/lib/"] {
            for middle in [
                "中",
                "\u{301}",
                "\u{600}",
                "\u{301}目录/👩\u{200d}💻/\u{600}",
                "🇯🇵/café",
            ] {
                for suffix in ["", "z", "abc.rs", "lib/\r\n/name.rs"] {
                    let path = format!("{prefix}{middle}{suffix}");
                    let expected = nucleo_matcher::chars::graphemes(&path).collect::<Vec<_>>();
                    assert_eq!(
                        path_text(&path, &mut buf),
                        Utf32Str::Unicode(&expected),
                        "{path:?}"
                    );
                }
            }
        }
    }

    #[test]
    fn decomposed_accents_do_not_shift_matching_or_highlights() {
        let files = vec!["cafe\u{301}-finder.rs".into(), "café-finder.rs".into()];
        let token = CancellationToken::new();
        let (items, total) = fuzzy_filter(&files, "'e-finder", 10, 1, &token).unwrap();
        assert_eq!(total, 2);
        for item in items {
            assert_eq!(item.indices, (3..11).collect::<Vec<_>>(), "{}", item.path);
        }
        let (exact, _) = fuzzy_filter(&files, &files[0], 1, 1, &token).unwrap();
        assert_eq!(exact[0].path, files[0]);
        assert_eq!(exact[0].indices, (0..14).collect::<Vec<_>>());
    }

    #[test]
    fn bounded_pages_match_a_complete_ranking_even_with_late_ties() {
        let mut files: Vec<String> = (0..8_100)
            .rev()
            .map(|n| match n % 3 {
                0 => format!("lib/{n:05}/ab.rs"),
                1 => format!("src/{n:05}/a___b.rs"),
                _ => format!("docs/{n:05}/readme.txt"),
            })
            .collect();
        files.push("ab".into());
        let token = CancellationToken::new();
        let (all, total) = fuzzy_filter(&files, "ab", files.len(), 1, &token).unwrap();
        assert_eq!(total, 5_401);
        assert_eq!(all[0].path, "ab");
        assert!(all.windows(2).all(|two| two[0].score > two[1].score
            || (two[0].score == two[1].score && two[0].path < two[1].path)));
        for max in [0, 1, 17, 200, 5_000] {
            for threads in [1, 4] {
                let (page, count) = fuzzy_filter(&files, "ab", max, threads, &token).unwrap();
                assert_eq!(count, total);
                assert_eq!(
                    serde_json::to_string(&page).unwrap(),
                    serde_json::to_string(&all[..max]).unwrap()
                );
            }
        }
        token.cancel();
        for query in ["", "ab"] {
            assert!(fuzzy_filter(&files, query, 1, 4, &token).is_none());
        }
    }

    #[test]
    fn fuzzy_filter_reports_total_before_truncation() {
        let files = vec!["a.rs".into(), "ab.rs".into(), "abc.rs".into()];
        let (items, total) = fuzzy_filter(&files, "a", 1, 0, &CancellationToken::new()).unwrap();

        assert_eq!(items.len(), 1);
        assert_eq!(total, 3);
    }

    #[test]
    fn grep_stops_between_reads_without_matching_an_incomplete_line() {
        // Simulate a stop while the first block is in flight. No complete
        // line has reached the sink, so it cannot stop the search itself.
        struct FirstBlock<'a>(&'a dyn Fn());
        impl io::Read for FirstBlock<'_> {
            fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
                (self.0)();
                (&b"partial"[..]).read(buf)
            }
        }

        for reached_ceiling in [false, true] {
            let scan = GrepScan::new(
                grep_regex::RegexMatcher::new("partial$").unwrap(),
                1,
                10,
                None,
            );
            let token = CancellationToken::new();
            let stop = || {
                assert!(scan.running(&token), "read again after the scan stopped");
                if reached_ceiling {
                    scan.ceiling_hit.store(true, Ordering::Relaxed);
                } else {
                    token.cancel();
                }
            };
            let reader = GrepReader {
                inner: FirstBlock(&stop),
                scan: &scan,
                token: &token,
            };
            let mut searcher = new_searcher();
            let result = searcher.search_reader(
                &scan.matcher,
                reader,
                UTF8(|_, _| panic!("a partial line was treated as a match")),
            );
            assert!(result.is_err());
            assert!(!scan.running(&token));
        }
    }

    #[test]
    fn grep_preserves_bom_decoding_and_final_lines_with_no_newline() {
        let root = temp_project();
        let text = "no hit\r\n中文 needle";
        let utf16: Vec<_> = format!("\u{feff}{text}")
            .encode_utf16()
            .flat_map(u16::to_le_bytes)
            .collect();
        fs::write(root.join("a.txt"), utf16).unwrap();
        fs::write(root.join("b.txt"), format!("\u{feff}{text}")).unwrap();
        let result = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(10),
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(result.total, 2);
        for item in result.items {
            assert_eq!(item.lnum, 2);
            assert_eq!(item.text, "中文 needle");
            assert_eq!(item.spans, [[8, 14]]);
        }
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn grep_literal_and_case_options_work() {
        let root = temp_project();
        fs::write(root.join("sample.txt"), "alpha [one]\nALPHA two\n").unwrap();

        let literal = handle_grep_sync(
            root.to_str().unwrap(),
            "[one]",
            GrepOptions {
                is_regex: false,
                ignore_case: false,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                file_cache: true,
                threads: 0,
            },
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        let folded = handle_grep_sync(
            root.to_str().unwrap(),
            "alpha",
            GrepOptions {
                is_regex: false,
                ignore_case: true,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                file_cache: true,
                threads: 0,
            },
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        assert_eq!(literal.items.len(), 1);
        assert_eq!(literal.items[0].col, 7);
        assert_eq!(literal.items[0].col_end, 12);
        assert_eq!(folded.items.len(), 2);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn grep_skips_binary_and_truncates_long_lines() {
        let root = temp_project();
        fs::write(root.join("bin.dat"), b"needle\x00binary").unwrap();
        let long = format!("{}needle", "x".repeat(600));
        fs::write(root.join("long.txt"), &long).unwrap();

        let items = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            GrepOptions {
                is_regex: false,
                ignore_case: false,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                file_cache: true,
                threads: 0,
            },
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        assert_eq!(items.items.len(), 1);
        assert_eq!(items.items[0].path, "long.txt");
        assert!(items.items[0].spans.is_empty());
        assert!(items.items[0].text.len() <= MAX_LINE_BYTES + '…'.len_utf8());
        assert!(items.items[0].text.ends_with('…'));
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn grep_keeps_complete_nonempty_byte_spans_for_editable_rows_only() {
        let root = temp_project();
        let name = root.join("source.txt");
        fs::write(
            name,
            format!(
                "中🙂hit hit  \r\n{}\n",
                "hit".repeat(MAX_SPANS_PER_LINE + 1)
            ),
        )
        .unwrap();
        let run = |pattern: &str| {
            let mut options = grep_options(10);
            options.is_regex = true;
            handle_grep_sync(
                root.to_str().unwrap(),
                pattern,
                options,
                None,
                None,
                &CancellationToken::new(),
            )
            .unwrap()
        };
        let result = run("hi[t]");
        assert_eq!(result.total, 2);
        assert_eq!(result.items[0].text, "中🙂hit hit  ");
        assert_eq!(result.items[0].spans, [[8, 11], [12, 15]]);
        assert!(result.items[1].spans.is_empty());
        assert!(run("^").items[0].spans.is_empty());
        fs::remove_dir_all(root).unwrap();
    }

    /// The wire format carried a `done` field from the start and nothing ever
    /// set it to false: every request produced exactly one event, so on a cold
    /// walk the panel said `Searching…` until the last file had been read.
    /// A streaming grep has to hand back usable results before the walk ends,
    /// and each batch has to be a correctly ordered snapshot in its own right
    /// — otherwise the rows would reshuffle under the user when the final
    /// batch lands.
    #[test]
    fn a_streaming_grep_reports_before_the_walk_finishes() {
        let root = temp_project();
        for file in 0..24 {
            let body: String = (0..8)
                .map(|line| format!("needle {file} {line}\n"))
                .collect();
            fs::write(root.join(format!("file{file:02}.txt")), body).unwrap();
        }

        let batches: Arc<std::sync::Mutex<Vec<Vec<GrepItem>>>> =
            Arc::new(std::sync::Mutex::new(Vec::new()));
        let collector = Arc::clone(&batches);
        let sink: GrepSink = Arc::new(move |items, _total, _exact| {
            collector.lock().unwrap().push(items);
        });

        let outcome = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            GrepOptions {
                is_regex: false,
                ignore_case: false,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                file_cache: true,
                threads: 0,
            },
            None,
            Some(sink),
            &CancellationToken::new(),
        )
        .unwrap();

        let batches = batches.lock().unwrap();
        assert!(
            !batches.is_empty(),
            "a streaming grep must report at least one partial batch"
        );
        for batch in batches.iter() {
            assert!(!batch.is_empty(), "an empty batch is not worth a repaint");
            assert!(batch.len() <= 20, "a partial batch still honours the cap");
            let mut sorted = batch.clone();
            sorted.sort();
            assert_eq!(
                &sorted, batch,
                "every batch is a correctly ordered snapshot"
            );
        }
        // A batch reports what the walk knew at the time, so a match found
        // later can sort in above it and displace it entirely — that is what
        // "refines" means, and why batches replace rather than accumulate.
        // What they may never contain is a row that is not a real match.
        let every_match: std::collections::BTreeSet<_> = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            GrepOptions {
                is_regex: false,
                ignore_case: false,
                max: 24 * 8,
                hidden: false,
                no_ignore: false,
                include_globs: Vec::new(),
                exclude_globs: Vec::new(),
                file_cache: true,
                threads: 0,
            },
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap()
        .items
        .into_iter()
        .collect();
        for batch in batches.iter() {
            for item in batch {
                assert!(every_match.contains(item), "{item:?} is not a real match");
            }
        }

        // At least one batch has to have been sent while results were still
        // incomplete; otherwise nothing was gained over the old single reply.
        assert!(
            batches.iter().any(|batch| batch != &outcome.items),
            "results must reach the panel before the walk finishes"
        );

        // Streaming must not change what the search actually found.
        assert_eq!(outcome.items.len(), 20);
        assert_eq!(outcome.total, 24 * 8);

        drop(batches);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn invalid_root_returns_a_useful_error() {
        let error = validate_root("/path/that/does/not/exist/simplefinder").unwrap_err();
        assert!(error.contains("cannot access root"));
    }

    /// A capped grep used to hand back whichever matches the walk threads
    /// happened to append first: results were accumulated in completion order
    /// and truncated *before* being sorted, so two identical queries returned
    /// two different subsets and `<C-q>` exported an arbitrary one of them.
    /// The bounded heap has to return the same prefix of the sorted result
    /// every time, and the count it reports has to be the real number of
    /// matches rather than the number that fit.
    #[test]
    fn a_capped_grep_is_deterministic_and_counts_every_match() {
        let root = temp_project();
        // Enough files, and enough matches per file, that the walk needs more
        // than one thread and more than one batch to finish.
        for file in 0..24 {
            let body: String = (0..8)
                .map(|line| format!("needle {file} {line}\n"))
                .collect();
            fs::write(root.join(format!("file{file:02}.txt")), body).unwrap();
        }

        let run = || {
            handle_grep_sync(
                root.to_str().unwrap(),
                "needle",
                GrepOptions {
                    is_regex: false,
                    ignore_case: false,
                    max: 20,
                    hidden: false,
                    no_ignore: false,
                    include_globs: Vec::new(),
                    exclude_globs: Vec::new(),
                    file_cache: true,
                    threads: 0,
                },
                None,
                None,
                &CancellationToken::new(),
            )
            .unwrap()
        };

        let first = run();
        assert_eq!(first.items.len(), 20, "the cap is honoured");
        assert_eq!(
            first.total,
            24 * 8,
            "every match is counted, not just the kept ones"
        );
        assert!(first.total_exact);
        assert!(
            first.total > first.items.len(),
            "the fixture must actually exceed the cap"
        );

        // The kept results are the first `max` of the fully sorted result,
        // which is the only subset a user can reason about.
        let mut sorted = first.items.clone();
        sorted.sort();
        assert_eq!(
            sorted, first.items,
            "results come back in (path, lnum, col) order"
        );
        assert_eq!(first.items[0].path, "file00.txt");
        assert_eq!(first.items[0].lnum, 1);

        for _ in 0..8 {
            let again = run();
            assert_eq!(
                serde_json::to_string(&again.items).unwrap(),
                serde_json::to_string(&first.items).unwrap(),
                "two runs of the same capped query must be byte-identical"
            );
            assert_eq!(again.total, first.total);
        }

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn count_only_hits_still_stream_progress_and_allow_late_promotions() {
        let root = temp_project();
        fs::write(root.join("b"), "中 hit hit\nhit\n").unwrap();
        fs::write(root.join("z"), "hit\n".repeat(100)).unwrap();
        fs::write(root.join("a"), "hit first\n").unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        let sink: GrepSink = Arc::new(move |items, total, exact| {
            tx.send((items, total, exact)).unwrap();
        });
        let matcher = grep_regex::RegexMatcher::new("hit").unwrap();
        let scan = GrepScan::new(matcher, 2, 1000, Some(sink));
        let matcher = scan.matcher_for_worker();
        let mut searcher = new_searcher();
        let token = CancellationToken::new();

        scan.visit(&mut searcher, &matcher, &root.join("b"), "b", &token);
        let (first, count, exact) = rx.try_recv().unwrap();
        assert_eq!((count, exact), (2, true));
        assert_eq!(first[0].spans, [[5, 8], [9, 12]]);
        assert!(scan.may_place("b"), "equal paths must still compare rows");
        assert!(!scan.may_place("z"));

        *scan.last_flush.lock().unwrap() = Instant::now() - STREAM_INTERVAL;
        scan.visit(&mut searcher, &matcher, &root.join("z"), "z", &token);
        let progress = rx.try_recv().unwrap();
        assert_eq!(progress, (first.clone(), 102, true));

        scan.visit(&mut searcher, &matcher, &root.join("a"), "a", &token);
        let result = scan.finish(&token, None);
        assert_eq!((result.total, result.total_exact), (103, true));
        assert_eq!(result.items[0].path, "a");
        assert_eq!(result.items[1], first[0]);
        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn a_superseded_stream_does_not_finish_a_page_or_return_a_cache_entry() {
        let root = temp_project();
        fs::write(root.join("file"), "hit hit\n".repeat(100)).unwrap();
        let token = CancellationToken::new();
        let cancel = token.clone();
        let sink: GrepSink = Arc::new(move |_, _, _| cancel.cancel());
        let result = handle_grep_sync(
            root.to_str().unwrap(),
            "hit",
            grep_options(100),
            None,
            Some(sink),
            &token,
        )
        .unwrap();
        assert!(token.is_cancelled());
        assert!(result.items.is_empty());
        assert!(!result.total_exact);
        assert!(result.walked.is_none());
        fs::remove_dir_all(root).unwrap();
    }

    /// Once the ceiling trips, the fast pass has counted files in worker
    /// completion order.  The deterministic replay must replace that result
    /// with the same canonical prefix for a cold walk, a cached list and the
    /// cache opt-out path (which has to collect its list only on fallback).
    #[test]
    fn a_ceiling_tripped_grep_is_deterministic_across_strategies() {
        let root = temp_project();
        for file in 0..120 {
            let body: String = (0..100)
                .map(|line| format!("needle {file} {line}\n"))
                .collect();
            fs::write(root.join(format!("file{file:03}.txt")), body).unwrap();
        }

        let mut options = grep_options(20);
        options.threads = 4;
        let run = |options: GrepOptions, cached: Option<Arc<Vec<String>>>| {
            handle_grep_sync(
                root.to_str().unwrap(),
                "needle",
                options,
                cached,
                None,
                &CancellationToken::new(),
            )
            .unwrap()
        };

        let first = run(options.clone(), None);
        assert!(!first.total_exact, "the fixture must trip the ceiling");
        assert_eq!(first.total, GREP_SCAN_CEILING_MIN);
        assert_eq!(first.items.len(), 20);
        assert_eq!(first.items[0].path, "file000.txt");
        assert_eq!(first.items[0].lnum, 1);
        assert!(
            first.walked.is_none(),
            "an inexact request must not publish its fallback list"
        );

        let expected = serde_json::to_string(&first.items).unwrap();
        for _ in 0..4 {
            let again = run(options.clone(), None);
            assert_eq!(again.total, first.total);
            assert_eq!(serde_json::to_string(&again.items).unwrap(), expected);
        }

        let files = Arc::new(
            (0..120)
                .map(|file| format!("file{file:03}.txt"))
                .collect::<Vec<_>>(),
        );
        for threads in [1, 4] {
            options.threads = threads;
            let cached = run(options.clone(), Some(Arc::clone(&files)));
            assert_eq!(cached.total, first.total);
            assert!(!cached.total_exact);
            assert_eq!(serde_json::to_string(&cached.items).unwrap(), expected);
        }

        options.file_cache = false;
        let opted_out = run(options, None);
        assert_eq!(opted_out.total, first.total);
        assert_eq!(serde_json::to_string(&opted_out.items).unwrap(), expected);
        assert!(opted_out.walked.is_none());

        fs::remove_dir_all(root).unwrap();
    }

    fn grep_options(max: usize) -> GrepOptions {
        GrepOptions {
            is_regex: false,
            ignore_case: false,
            max,
            hidden: false,
            no_ignore: false,
            include_globs: Vec::new(),
            exclude_globs: Vec::new(),
            file_cache: true,
            threads: 0,
        }
    }

    /// Interactive grep sends a request per keystroke, and each one used to
    /// re-walk the tree.  A grep that walks now hands its file list back so the
    /// next one can skip the walk — which is only sound if that list is
    /// *exactly* what the file finder would have cached itself.
    #[tokio::test]
    async fn a_walking_grep_publishes_the_list_the_file_finder_would_have() {
        let root = temp_project();
        fs::create_dir_all(root.join("src")).unwrap();
        fs::write(root.join("src/one.txt"), "needle\n").unwrap();
        fs::write(root.join("src/two.txt"), "nothing\n").unwrap();
        fs::write(root.join("three.txt"), "needle\n").unwrap();

        let outcome = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(20),
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        let cache: FileCache = Arc::new(RwLock::new(CacheState::default()));
        let tracked = begin_file_search(&cache, root.to_str().unwrap())
            .await
            .unwrap();
        let options = WalkOptions {
            hidden: false,
            no_ignore: false,
            include_globs: &[],
            exclude_globs: &[],
            threads: 0,
        };
        let walked = get_or_walk_files(&cache, &tracked, &options, &CancellationToken::new())
            .await
            .unwrap()
            .unwrap();

        assert_eq!(
            outcome.walked.as_deref(),
            Some(walked.as_slice()),
            "a completed grep walk yields the file finder's list, sorted"
        );

        // And it really does land in the cache the next request reads.
        let key = walk_cache_key(&tracked.path, &options).unwrap();
        assert!(cached_files(&cache, &tracked, &key).await.is_some());
        publish_files(
            &cache,
            &tracked,
            key.clone(),
            Arc::new(outcome.walked.unwrap()),
            &CancellationToken::new(),
        )
        .await;
        assert_eq!(
            cached_files(&cache, &tracked, &key).await.unwrap().as_ref(),
            walked.as_ref()
        );

        fs::remove_dir_all(root).unwrap();
    }

    /// `g:simplefinder_grep_cache = 0` opts out of the shared list, and an
    /// older plugin never sends the field at all.  Both promise the pre-0.5
    /// behaviour, so a walk made for such a request must not build a list:
    /// serve() drops it unread, and sending, buffering and sorting one String
    /// per file in the tree — 100k of them on every keystroke that reaches a
    /// monorepo daemon — is exactly the cost the opt-out exists to avoid.
    #[test]
    fn a_grep_that_opted_out_of_the_cache_builds_no_list() {
        let root = temp_project();
        fs::write(root.join("a.txt"), "needle\n").unwrap();
        fs::write(root.join("b.txt"), "nothing\n").unwrap();

        let mut options = grep_options(20);
        options.file_cache = false;
        let outcome = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            options,
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        assert_eq!(outcome.total, 1, "the grep itself is unaffected");
        assert!(
            outcome.walked.is_none(),
            "a walk nobody asked to share must not collect and sort the tree"
        );

        fs::remove_dir_all(root).unwrap();
    }

    /// The cached list is the whole candidate set: a file missing from it is
    /// not searched, which is what proves the walk was skipped rather than
    /// merely made redundant.
    #[test]
    fn a_cached_grep_reads_the_list_instead_of_the_tree() {
        let root = temp_project();
        fs::write(root.join("a.txt"), "needle\n").unwrap();
        fs::write(root.join("b.txt"), "needle\n").unwrap();

        let walked = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(20),
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(walked.total, 2, "the walk sees both files");

        let from_full_list = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(20),
            Some(Arc::new(vec!["a.txt".to_owned(), "b.txt".to_owned()])),
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(
            serde_json::to_string(&from_full_list.items).unwrap(),
            serde_json::to_string(&walked.items).unwrap(),
            "the same files produce the same results whichever way they were found"
        );
        assert_eq!(from_full_list.total, walked.total);
        assert!(
            from_full_list.walked.is_none(),
            "a cached grep walked nothing and must not claim to have"
        );

        let partial = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(20),
            Some(Arc::new(vec!["a.txt".to_owned()])),
            None,
            &CancellationToken::new(),
        )
        .unwrap();
        assert_eq!(
            partial.items.len(),
            1,
            "only the listed file is searched — the tree is never consulted"
        );
        assert_eq!(partial.items[0].path, "a.txt");

        fs::remove_dir_all(root).unwrap();
    }

    /// A walk the scan ceiling cut short has seen part of the tree.  Caching
    /// that as the project's file list would make every later search blind to
    /// the rest of it, so it must not be published.
    #[test]
    fn a_truncated_walk_publishes_nothing() {
        let root = temp_project();
        let flood: String =
            std::iter::repeat_n("needle\n", GREP_SCAN_CEILING_MIN + 2_000).collect();
        fs::write(root.join("flood.txt"), flood).unwrap();
        fs::write(root.join("quiet.txt"), "nothing\n").unwrap();

        let outcome = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            grep_options(1),
            None,
            None,
            &CancellationToken::new(),
        )
        .unwrap();

        assert!(!outcome.total_exact, "the ceiling stopped this scan");
        assert!(
            outcome.walked.is_none(),
            "a partial tree must never be cached as the whole one"
        );

        fs::remove_dir_all(root).unwrap();
    }

    #[tokio::test]
    async fn path_globs_limit_file_walk_and_grep() {
        let root = temp_project();
        fs::create_dir_all(root.join("src")).unwrap();
        fs::create_dir_all(root.join("docs")).unwrap();
        fs::write(root.join("src/keep.rs"), "fn needle() {}\n").unwrap();
        fs::write(root.join("src/skip.generated.rs"), "fn needle() {}\n").unwrap();
        fs::write(root.join("docs/readme.md"), "needle\n").unwrap();

        let include = vec!["*.rs".to_owned()];
        let exclude = vec!["*.generated.rs".to_owned()];
        let cache: FileCache = Arc::new(RwLock::new(CacheState::default()));
        let tracked = begin_file_search(&cache, root.to_str().unwrap())
            .await
            .unwrap();
        let token = CancellationToken::new();
        let options = WalkOptions {
            hidden: false,
            no_ignore: false,
            include_globs: &include,
            exclude_globs: &exclude,
            threads: 0,
        };
        let files = get_or_walk_files(&cache, &tracked, &options, &token)
            .await
            .unwrap()
            .unwrap();
        assert_eq!(files.as_ref(), &["src/keep.rs"]);
        let warm = get_or_walk_files(&cache, &tracked, &options, &token)
            .await
            .unwrap()
            .unwrap();
        assert!(Arc::ptr_eq(&files, &warm));
        let invalid = get_or_walk_files(
            &cache,
            &tracked,
            &WalkOptions {
                include_globs: &["[unclosed".to_owned()],
                ..options
            },
            &token,
        )
        .await
        .unwrap_err();
        assert!(invalid.contains("invalid include glob"));

        // The cache key includes the complete filter snapshot. Reusing this
        // root with another include set must walk/cache a distinct path list.
        let markdown = get_or_walk_files(
            &cache,
            &tracked,
            &WalkOptions {
                hidden: false,
                no_ignore: false,
                include_globs: &["*.md".to_owned()],
                exclude_globs: &[],
                threads: 0,
            },
            &token,
        )
        .await
        .unwrap()
        .unwrap();
        assert_eq!(markdown.as_ref(), &["docs/readme.md"]);
        assert_eq!(cache.read().await.entries.len(), 2);

        let grepped = handle_grep_sync(
            root.to_str().unwrap(),
            "needle",
            GrepOptions {
                is_regex: false,
                ignore_case: false,
                max: 20,
                hidden: false,
                no_ignore: false,
                include_globs: include,
                exclude_globs: exclude,
                file_cache: true,
                threads: 0,
            },
            None,
            None,
            &token,
        )
        .unwrap();
        assert_eq!(grepped.total, 1);
        assert!(grepped.total_exact);
        assert_eq!(grepped.items.len(), 1);
        assert_eq!(grepped.items[0].path, "src/keep.rs");

        fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn invalid_or_inverted_path_globs_are_rejected() {
        let root = temp_project();
        let malformed = build_path_overrides(&root, &["[unclosed".to_owned()], &[])
            .expect_err("an invalid glob must not silently match the wrong files");
        assert!(malformed.contains("invalid include glob"));

        let inverted = build_path_overrides(&root, &["!*.rs".to_owned()], &[])
            .expect_err("the separate include/exclude API must not be inverted with !");
        assert!(inverted.contains("must not start with !"));
        fs::remove_dir_all(root).unwrap();
    }

    use std::time::Duration;

    #[tokio::test]
    async fn retired_walks_cannot_rewarm_the_cache_or_send_final_results() {
        let path = temp_project();
        let cache: FileCache = Arc::new(RwLock::new(CacheState::default()));
        let options = WalkOptions {
            hidden: false,
            no_ignore: false,
            include_globs: &[],
            exclude_globs: &[],
            threads: 1,
        };
        let before_files = begin_file_search(&cache, path.to_str().unwrap())
            .await
            .unwrap();
        let before_grep = begin_file_search(&cache, path.to_str().unwrap())
            .await
            .unwrap();
        let token = CancellationToken::new();
        let key = walk_cache_key(&before_files.path, &options).unwrap();
        publish_files(
            &cache,
            &before_grep,
            key.clone(),
            Arc::new(vec!["stale".into()]),
            &token,
        )
        .await;
        assert!(cached_files(&cache, &before_files, &key).await.is_some());

        invalidate_file_cache(&cache, &[before_files.path.join("retired")]).await;
        let after = begin_file_search(&cache, path.to_str().unwrap())
            .await
            .unwrap();
        assert!(cached_files(&cache, &after, &key).await.is_none());
        assert!(
            !publish_files(
                &cache,
                &before_files,
                key.clone(),
                Arc::new(vec!["retired".into()]),
                &token,
            )
            .await
        );
        assert!(
            !publish_files(
                &cache,
                &before_grep,
                key.clone(),
                Arc::new(vec!["retired".into()]),
                &token,
            )
            .await
        );
        assert!(cached_files(&cache, &after, &key).await.is_none());

        let (sender, mut receiver) = tokio::sync::mpsc::channel(2);
        let tx = EventTx::new(sender);
        let late = Event::Error {
            id: 41,
            message: "retired search".into(),
        };
        let fresh = Event::Error {
            id: 42,
            message: "current search".into(),
        };
        send_search_event(&tx, &late, &cache, &before_files, &token).await;
        send_search_event(&tx, &late, &cache, &before_grep, &token).await;
        send_search_event(&tx, &fresh, &cache, &after, &token).await;
        let received: serde_json::Value =
            serde_json::from_str(&receiver.try_recv().unwrap()).unwrap();
        assert_eq!(received["id"], 42);
        assert!(receiver.try_recv().is_err());
        fs::remove_dir_all(path).unwrap();
    }

    fn cache_entry(age: Duration) -> CacheEntry {
        CacheEntry {
            root: PathBuf::new(),
            files: Arc::new(Vec::new()),
            created: Instant::now() - age,
        }
    }

    #[test]
    fn stale_cache_entries_are_dropped() {
        // The TTL used to decide only whether an entry could be *served*;
        // nothing ever removed it, so the daemon retained the full path list
        // of every project searched for the lifetime of the session.
        let mut cache = HashMap::new();
        cache.insert("fresh".to_string(), cache_entry(Duration::from_secs(0)));
        cache.insert(
            "stale".to_string(),
            cache_entry(Duration::from_secs(CACHE_TTL_SECS + 1)),
        );

        prune_cache(&mut cache);

        assert!(cache.contains_key("fresh"));
        assert!(
            !cache.contains_key("stale"),
            "an expired entry must be evicted"
        );
    }

    #[test]
    fn the_cache_is_bounded_and_evicts_the_oldest() {
        let mut cache = HashMap::new();
        // All fresh, so only the size bound can evict. Ages are staggered so
        // "oldest" is well defined.
        for i in 0..(CACHE_MAX_ROOTS + 4) {
            cache.insert(
                format!("root{i}"),
                cache_entry(Duration::from_millis(i as u64)),
            );
        }

        prune_cache(&mut cache);

        assert_eq!(cache.len(), CACHE_MAX_ROOTS);
        // The four highest indices are the oldest, so they are the ones gone.
        for i in (CACHE_MAX_ROOTS)..(CACHE_MAX_ROOTS + 4) {
            assert!(
                !cache.contains_key(&format!("root{i}")),
                "root{i} should have been evicted"
            );
        }
        assert!(cache.contains_key("root0"), "the newest entry must survive");
    }
}
