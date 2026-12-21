#[cfg(all(target_os = "linux", target_arch = "x86_64"))]
mod selected_line_preview;

use serde::{Deserialize, Serialize};
use std::{
    collections::{HashMap, HashSet},
    path::{Path, PathBuf},
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use tokio::io::{self, AsyncBufReadExt, AsyncRead, AsyncWrite, AsyncWriteExt, BufReader};
use tokio::sync::{OwnedSemaphorePermit, Semaphore};
use tokio::task::{JoinError, JoinSet};

const GIT_TIMEOUT: Duration = Duration::from_secs(15);
/// How long one event waits for a full stdout queue before the session is
/// declared stalled and torn down.  See [`EventTx`].
const EVENT_SEND_TIMEOUT: Duration = Duration::from_secs(2);
const MAX_CONCURRENT_GIT_REQUESTS: usize = 4;
const MAX_REQUEST_PATH_BYTES: usize = 4096;
// Live hunk requests carry whole buffer contents.
const MAX_CONTENT_BYTES: usize = 2 * 1024 * 1024;
// A valid request may expand sixfold when JSON escapes ASCII control bytes.
// Every bounded field one request may carry at once has to appear here, or the
// reader refuses a record each field validator would accept: `hunks` carries a
// path, buffer content, an exec argv prefix and an explicit cwd together (see
// [`validate_request_target`]).  Keep enough headroom for the envelope and a
// maximum-width u64 request ID.
const MAX_REQUEST_LINE_BYTES: usize = (MAX_REQUEST_PATH_BYTES
    + MAX_CONTENT_BYTES
    + MAX_EXEC_PREFIX_ELEMENTS * MAX_REQUEST_PATH_BYTES
    + MAX_REQUEST_PATH_BYTES)
    * 6
    + 1024;
const MAX_OUTPUT_LINES: usize = 200_000;
const MAX_PENDING_INDEX_MUTATIONS: usize = 1024;
const PROTOCOL_VERSION: u32 = 5;
const CAP_REPOSITORY_FILE_OPS: &str = "repository_file_ops";
const CAP_BRANCH_SUMMARY: &str = "branch_summary";
const CAP_BLAME_LINE: &str = "blame_line";
const CAP_HUNK_RANGE: &str = "hunk_range";
const CAP_REPO_WATCH: &str = "repo_watch";
const CAP_REF_COMPARE: &str = "ref_compare";
const CAP_CHANGED_SEARCH: &str = "changed_search";
/// Requests may carry an `exec` argv prefix and an explicit `cwd`, so git can
/// run on another machine (see [`GitTarget`]).  A client gates on this rather
/// than sending a prefix an older daemon would silently ignore -- which would
/// run *local* git on a remote path and report "not a git repository".
const CAP_REMOTE_EXEC: &str = "remote_exec";
/// Prefixed requests get their own, smaller pool: an SSH session that has
/// stalled must not hold the permits local repositories are waiting for.
const MAX_CONCURRENT_REMOTE_GIT_REQUESTS: usize = 2;
/// And their own bound on what may queue for that pool.  Everything above it
/// is refused outright, so a connection that went away cannot pile up fifteen
/// seconds of timeout per request behind itself.
const MAX_QUEUED_REMOTE_GIT_REQUESTS: usize = 32;
const MAX_EXEC_PREFIX_ELEMENTS: usize = 16;
const GIT_REPOSITORY_ENV_VARS: [&str; 8] = [
    "GIT_DIR",
    "GIT_WORK_TREE",
    "GIT_INDEX_FILE",
    "GIT_OBJECT_DIRECTORY",
    "GIT_ALTERNATE_OBJECT_DIRECTORIES",
    "GIT_COMMON_DIR",
    "GIT_CEILING_DIRECTORIES",
    "GIT_DISCOVERY_ACROSS_FILESYSTEM",
];

#[derive(Debug, Deserialize)]
#[serde(tag = "type")]
enum Request {
    #[serde(rename = "version")]
    Version { id: u64 },
    /// Whole-file blame, for the sidebar.
    #[serde(rename = "blame")]
    Blame {
        id: u64,
        path: String,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Blame for a single line (`git blame -L`). The inline annotation shows
    /// one line at a time, and blaming the whole file to render it costs
    /// seconds on a large file with deep history.
    #[serde(rename = "blame_line")]
    BlameLine {
        id: u64,
        path: String,
        lnum: u32,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Commit history that touched one file.
    #[serde(rename = "log")]
    Log {
        id: u64,
        path: String,
        #[serde(default)]
        limit: u32,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Repository-wide commit graph (`git log --graph`), with paging.
    #[serde(rename = "graph_log")]
    GraphLog {
        id: u64,
        path: String,
        #[serde(default)]
        limit: u32,
        #[serde(default)]
        skip: u32,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },

    /// A local ref picker. No commit requests the list, an exact commit
    /// requests a checked snapshot of the current path at that commit.
    #[serde(rename = "ref_compare")]
    RefCompare {
        id: u64,
        path: String,
        #[serde(default)]
        commit: Option<String>,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// A commit (message plus patch), optionally restricted to one file.
    #[serde(rename = "show")]
    Show {
        id: u64,
        path: String,
        rev: String,
        #[serde(default)]
        file: Option<String>,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// File contents at a revision, for diff-against-rev.
    #[serde(rename = "cat")]
    Cat {
        id: u64,
        path: String,
        rev: String,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Branch plus changed-file list for the repository containing `path`.
    #[serde(rename = "status")]
    Status {
        id: u64,
        path: String,
        /// Some requests need individual untracked files and tracked buffers
        /// whose only modifications are in Vim. Ordinary status stays cheap.
        #[serde(default)]
        grep_buffers: Option<Vec<String>>,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Current ref and upstream distance only, for the statusline API. Unlike
    /// `status` this reads two refs and never walks the worktree, so it is
    /// cheap enough to run once per repository on buffer entry.
    #[serde(rename = "branch")]
    Branch {
        id: u64,
        path: String,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Working-tree-vs-index hunks for one file (`git diff -U0`). With
    /// `content` the buffer text is diffed against the index instead of the
    /// file on disk, so signs can track unsaved edits.
    #[serde(rename = "hunks")]
    Hunks {
        id: u64,
        path: String,
        #[serde(default)]
        content: Option<String>,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Stage the hunk covering line `lnum` (`git apply --cached`). With
    /// `last_lnum` set, every hunk overlapping `lnum..=last_lnum` goes in one
    /// patch instead; omitting it means a one-line range, which is what a
    /// client that predates hunk ranges sends.
    #[serde(rename = "stage")]
    Stage {
        id: u64,
        path: String,
        lnum: u32,
        #[serde(default)]
        last_lnum: Option<u32>,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Revert the hunk covering line `lnum` (or the `lnum..=last_lnum` range)
    /// in the working tree.
    #[serde(rename = "undo")]
    Undo {
        id: u64,
        path: String,
        lnum: u32,
        #[serde(default)]
        last_lnum: Option<u32>,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Stage or unstage one file or the whole repository. Repository-wide
    /// operations use "add_all"/"reset_all" and ignore `file`.
    #[serde(rename = "file_op")]
    FileOp {
        id: u64,
        path: String,
        op: String,
        file: String,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Watch the repository containing `path` and report changes to it. One
    /// watch per repository is enough; asking again is acknowledged and
    /// otherwise ignored.
    #[serde(rename = "watch")]
    Watch {
        id: u64,
        path: String,
        #[serde(default)]
        interval_ms: Option<u64>,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// The full message of HEAD, used to pre-fill an amend so the user edits
    /// the existing message instead of retyping it.
    #[serde(rename = "commit_message")]
    CommitMessage {
        id: u64,
        path: String,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
    /// Commit what is staged. The message arrives over stdin rather than as an
    /// argv entry, so it can contain newlines and needs no shell quoting.
    #[serde(rename = "commit")]
    Commit {
        id: u64,
        path: String,
        message: String,
        /// Vim has no distinct boolean in many contexts -- `<bang>0` and most
        /// option reads produce 0 or 1 -- so accept a number here as well as a
        /// JSON boolean rather than rejecting the whole request.
        #[serde(default, deserialize_with = "lenient_bool")]
        amend: bool,
        #[serde(default)]
        exec: Vec<String>,
        #[serde(default)]
        cwd: Option<String>,
    },
}

/// Where a request's git runs.  Every path-carrying request may add two
/// optional fields on top of `path`:
///
/// * `exec` -- an argv prefix.  Empty (the default) means the local `git` in
///   this process's PATH.  Non-empty means the git of some other machine,
///   reached through the given program: the daemon runs
///   `<exec...> git -C <cwd> <args>` and lets the prefix carry argv and stdin
///   across.  SimpleRemote's `simpleremote-daemon exec ... --` is the intended
///   prefix (it quotes each element for the remote shell individually), so
///   `commit -F -` and `apply` keep working through it unchanged.
/// * `cwd` -- the directory git runs in.  Without it the daemon guesses from
///   `path` by asking the *local* filesystem whether it is a directory, which
///   is meaningless for a path that lives elsewhere; a remote request must
///   therefore always carry it.
///
/// Both are additive: a client that predates them sends neither and gets the
/// local behaviour it always had.
#[derive(Debug, Clone, PartialEq, Eq)]
struct GitTarget {
    exec: Vec<String>,
    dir: PathBuf,
}

impl GitTarget {
    fn local(dir: PathBuf) -> Self {
        Self {
            exec: Vec::new(),
            dir,
        }
    }

    fn from_request(path: &str, cwd: Option<String>, exec: Vec<String>) -> Self {
        let dir = match cwd {
            Some(cwd) if !cwd.is_empty() => PathBuf::from(cwd),
            _ => file_dir(path),
        };
        Self { exec, dir }
    }

    fn is_remote(&self) -> bool {
        !self.exec.is_empty()
    }

    /// The same machine, another directory.
    fn with_dir(&self, dir: PathBuf) -> Self {
        Self {
            exec: self.exec.clone(),
            dir,
        }
    }
}

#[derive(Debug, Serialize, Clone, Default, PartialEq, Eq)]
struct CommitInfo {
    author: String,
    /// Bare address, angle brackets stripped, for `%e` in the annotation.
    email: String,
    time: i64,
    summary: String,
}

#[derive(Debug, Serialize, PartialEq, Eq)]
struct LogEntry {
    sha: String,
    author: String,
    time: i64,
    subject: String,
}

/// One rendered `git log --graph` line. Connector-only lines (for example
/// `|/` or `| *` without a commit) carry an empty `sha` and empty fields.
#[derive(Debug, Serialize, PartialEq, Eq)]
struct GraphRow {
    graph: String,
    sha: String,
    date: String,
    author: String,
    refs: String,
    subject: String,
}

#[derive(Debug, Serialize, PartialEq, Eq)]
struct Hunk {
    old_start: u32,
    old_count: u32,
    new_start: u32,
    new_count: u32,
    /// The `@@` header plus the hunk body, for previews.
    lines: Vec<String>,
}

#[derive(Debug, Serialize, PartialEq, Eq)]
struct StatusEntry {
    xy: String,
    path: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    orig: Option<String>,
}

#[derive(Debug, Serialize)]
#[serde(tag = "type")]
enum Event {
    #[serde(rename = "version")]
    Version {
        id: u64,
        version: &'static str,
        protocol: u32,
        capabilities: HashMap<&'static str, bool>,
    },
    #[serde(rename = "blame")]
    Blame {
        id: u64,
        path: String,
        lines: Vec<String>,
        commits: HashMap<String, CommitInfo>,
    },
    #[serde(rename = "blame_line")]
    BlameLine {
        id: u64,
        path: String,
        lnum: u32,
        /// All zeroes for a line that is not committed yet.
        sha: String,
        author: String,
        email: String,
        time: i64,
        summary: String,
    },
    #[serde(rename = "log")]
    Log {
        id: u64,
        path: String,
        entries: Vec<LogEntry>,
    },
    #[serde(rename = "graph_log")]
    GraphLog {
        id: u64,
        path: String,
        skip: u32,
        rows: Vec<GraphRow>,
    },
    #[serde(rename = "ref_list")]
    RefList { id: u64, refs: Vec<Reference> },
    #[serde(rename = "ref_file")]
    RefFile {
        id: u64,
        lines: Vec<String>,
        eol: bool,
    },
    #[serde(rename = "show")]
    Show { id: u64, lines: Vec<String> },
    #[serde(rename = "cat")]
    Cat { id: u64, lines: Vec<String> },
    #[serde(rename = "status")]
    Status {
        id: u64,
        path: String,
        /// Repository root the entries are relative to; empty when git could
        /// not say.  Additive, like `ahead`/`behind`.
        root: String,
        branch: String,
        /// Upstream distance, for statusline consumers. Additive fields: a
        /// client that predates them simply never reads them.
        ahead: i64,
        behind: i64,
        entries: Vec<StatusEntry>,
    },
    #[serde(rename = "branch")]
    Branch {
        id: u64,
        path: String,
        /// Branch name, or the short sha when HEAD is detached.
        head: String,
        ahead: i64,
        behind: i64,
    },
    #[serde(rename = "hunks")]
    Hunks {
        id: u64,
        path: String,
        hunks: Vec<Hunk>,
    },
    #[serde(rename = "hunk_op")]
    HunkOp {
        id: u64,
        action: &'static str,
        path: String,
    },
    /// Acknowledges a `watch`, naming the repository root that will be
    /// reported and how often it is polled.
    #[serde(rename = "watch")]
    Watch {
        id: u64,
        path: String,
        interval_ms: u64,
    },
    /// Unsolicited: something moved in a watched repository. Carries `id: 0`
    /// because it answers no request.
    #[serde(rename = "repo_change")]
    RepoChange { id: u64, path: String },
    #[serde(rename = "file_op")]
    FileOp { id: u64, op: String, path: String },
    #[serde(rename = "commit_message")]
    CommitMessage {
        id: u64,
        path: String,
        lines: Vec<String>,
    },
    #[serde(rename = "commit")]
    Commit {
        id: u64,
        path: String,
        /// Short sha of the new commit.
        sha: String,
        subject: String,
        /// git's own summary line, shown verbatim so the user sees exactly
        /// what git reported.
        summary: String,
    },
    #[serde(rename = "error")]
    Error { id: u64, message: String },
}

/// The stdout queue, plus one fail-closed bit every clone shares.
///
/// Sends used to be awaited with no deadline.  A client that stopped reading
/// therefore parked whichever task was sending -- and, once the 1024-line queue
/// filled, the read loop behind it -- for as long as it liked, so stdin EOF was
/// never observed and the daemon outlived the Vim that started it.  Now one
/// deadline fails the protocol session as a whole; `wait_stalled` is how the
/// read loop learns of it while blocked on the next request line.
#[derive(Clone)]
struct EventTx {
    sender: tokio::sync::mpsc::Sender<String>,
    stalled: Arc<AtomicBool>,
    stalled_notify: Arc<tokio::sync::Notify>,
}

impl EventTx {
    fn new(sender: tokio::sync::mpsc::Sender<String>) -> Self {
        Self {
            sender,
            stalled: Arc::new(AtomicBool::new(false)),
            stalled_notify: Arc::new(tokio::sync::Notify::new()),
        }
    }

    fn is_stalled(&self) -> bool {
        self.stalled.load(Ordering::Acquire)
    }

    /// Nothing will read another event: the client hung up, or it stopped
    /// reading for longer than [`EVENT_SEND_TIMEOUT`].
    fn is_closed(&self) -> bool {
        self.is_stalled() || self.sender.is_closed()
    }

    fn mark_stalled(&self) {
        if !self.stalled.swap(true, Ordering::AcqRel) {
            // notify_one stores a permit when the read loop has created but not
            // yet polled its Notified future; notify_waiters would lose that
            // transition in precisely that window.
            self.stalled_notify.notify_one();
        }
    }

    /// Resolves once the session is stalled, and never otherwise.
    async fn wait_stalled(&self) {
        loop {
            // Register before checking the bit, so a transition between the
            // check and the await cannot be lost.
            let notified = self.stalled_notify.notified();
            if self.is_stalled() {
                return;
            }
            notified.await;
        }
    }
}

/// Operations that mutate the index, plus hunk undo whose patch must be based
/// on a stable index.  A single FIFO worker owns this queue, so mutations are
/// applied in request order instead of racing in the general-purpose request
/// pool and intermittently failing on `index.lock`.
enum IndexMutation {
    HunkStage {
        id: u64,
        path: String,
        target: GitTarget,
        lnum: u32,
        last_lnum: u32,
    },
    HunkUndo {
        id: u64,
        path: String,
        target: GitTarget,
        lnum: u32,
        last_lnum: u32,
    },
    FileOp {
        id: u64,
        path: String,
        target: GitTarget,
        op: String,
        file: String,
    },
    Commit {
        id: u64,
        path: String,
        target: GitTarget,
        message: String,
        amend: bool,
    },
    #[cfg(test)]
    Probe {
        id: u64,
        delay_ms: u64,
        observed: Arc<std::sync::Mutex<Vec<u64>>>,
    },
}

impl IndexMutation {
    fn id(&self) -> u64 {
        match self {
            Self::HunkStage { id, .. }
            | Self::HunkUndo { id, .. }
            | Self::FileOp { id, .. }
            | Self::Commit { id, .. } => *id,
            #[cfg(test)]
            Self::Probe { id, .. } => *id,
        }
    }
}

fn protocol_capabilities() -> HashMap<&'static str, bool> {
    HashMap::from([
        (CAP_REPOSITORY_FILE_OPS, true),
        (CAP_BRANCH_SUMMARY, true),
        (CAP_BLAME_LINE, true),
        (CAP_HUNK_RANGE, true),
        (CAP_REPO_WATCH, true),
        (CAP_REF_COMPARE, true),
        (CAP_CHANGED_SEARCH, true),
        (CAP_REMOTE_EXEC, true),
    ])
}

async fn stdout_writer<W>(mut out: W, mut rx: tokio::sync::mpsc::Receiver<String>) -> io::Result<()>
where
    W: AsyncWrite + Unpin,
{
    while let Some(line) = rx.recv().await {
        out.write_all(line.as_bytes()).await?;
        out.write_all(b"\n").await?;
        out.flush().await?;
    }
    Ok(())
}

async fn send_event(out: &EventTx, evt: &Event) {
    if out.is_stalled() {
        return;
    }
    if let Ok(line) = serde_json::to_string(evt) {
        match tokio::time::timeout(EVENT_SEND_TIMEOUT, out.sender.send(line)).await {
            Ok(Ok(())) => {}
            Ok(Err(_)) | Err(_) => out.mark_stalled(),
        }
    }
}

// ---------------------------------------------------------------------------
// Git plumbing
// ---------------------------------------------------------------------------

/// Accept `true`/`false`, `0`/`1`, or a missing field. The Vim side routinely
/// has numeric booleans, and a type error there would fail an entire request
/// for a flag that is merely off.
fn lenient_bool<'de, D>(deserializer: D) -> Result<bool, D::Error>
where
    D: serde::Deserializer<'de>,
{
    use serde::Deserialize;
    Ok(match serde_json::Value::deserialize(deserializer)? {
        serde_json::Value::Bool(value) => value,
        serde_json::Value::Number(value) => value.as_i64().unwrap_or(0) != 0,
        serde_json::Value::Null => false,
        _ => false,
    })
}

fn file_dir(path: &str) -> PathBuf {
    let path = Path::new(path);
    if path.is_dir() {
        path.to_path_buf()
    } else {
        path.parent()
            .filter(|parent| !parent.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."))
            .to_path_buf()
    }
}

fn file_name(path: &str) -> Result<String, String> {
    Path::new(path)
        .file_name()
        .map(|name| name.to_string_lossy().into_owned())
        .ok_or_else(|| format!("path has no file name: {path}"))
}

/// Colour is decided per command by `color.<slot>`, and `color.ui` is only the
/// fallback those slots default to -- so `color.ui=false` alone does *not* turn
/// colour off for a user who set the more specific key. Measured on git 2.43:
/// with `color.diff=always`, `-c color.ui=false git show` still emits escapes,
/// and `git branch` still does under `color.branch=always`. Every slot that can
/// force colour on therefore has to be named. `color.decorate` is not one of
/// them: its sub-keys hold colour names, not always/never, so decorations
/// follow the log's own colour decision, which `color.diff` here settles.
const GIT_COLOUR_ARGS: [&str; 22] = [
    "-c",
    "color.ui=false",
    "-c",
    "color.advice=false",
    "-c",
    "color.branch=false",
    "-c",
    "color.diff=false",
    "-c",
    "color.grep=false",
    "-c",
    "color.interactive=false",
    "-c",
    "color.push=false",
    "-c",
    "color.remote=false",
    "-c",
    "color.showBranch=false",
    "-c",
    "color.status=false",
    "-c",
    "color.transport=false",
];

fn git_command(target: &GitTarget, args: &[&str]) -> tokio::process::Command {
    if let Some((program, prefix)) = target.exec.split_first() {
        // Another machine's git, reached through the prefix.  `-C` names the
        // directory on *that* side, so no current_dir here: the prefix runs
        // wherever this daemon does, and the directory need not exist locally
        // at all.  The environment is left alone as well -- GIT_OPTIONAL_LOCKS
        // and the GIT_DIR family would only reach the local ssh/docker client,
        // never the git it starts.
        let mut command = tokio::process::Command::new(program);
        command
            .args(prefix)
            .arg("git")
            .arg("-C")
            .arg(&target.dir)
            .args(GIT_COLOUR_ARGS)
            .args(args)
            .kill_on_drop(true);
        return command;
    }
    let mut command = tokio::process::Command::new("git");
    command
        // `color.ui = always` (and its per-command siblings) is a common
        // setting for people who pipe git through a pager, and git honours it
        // even when stdout is not a tty. Everything we parse or render would
        // then carry ANSI escapes: the commit graph shows a literal
        // "\x1b[31m|", its columns stop lining up and the sha syntax match
        // stops matching. Only the diff paths passed --no-color, so putting it
        // here covers blame, log, show and status too, and no subcommand added
        // later can forget it.
        .args(GIT_COLOUR_ARGS)
        .args(args)
        .current_dir(&target.dir)
        .env("GIT_OPTIONAL_LOCKS", "0")
        .kill_on_drop(true);
    for variable in GIT_REPOSITORY_ENV_VARS {
        command.env_remove(variable);
    }
    command
}

async fn run_git_coded_bytes(
    target: &GitTarget,
    args: &[&str],
    ok_codes: &[i32],
) -> Result<Vec<u8>, String> {
    let output = tokio::time::timeout(GIT_TIMEOUT, git_command(target, args).output())
        .await
        .map_err(|_| {
            format!(
                "git {} timed out after {} seconds",
                args.first().copied().unwrap_or(""),
                GIT_TIMEOUT.as_secs()
            )
        })?
        .map_err(|error| format!("failed to run git: {error}"))?;

    let accepted = output.status.success()
        || output
            .status
            .code()
            .is_some_and(|code| ok_codes.contains(&code));
    if !accepted {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let first = stderr.lines().next().unwrap_or("git command failed");
        return Err(first.to_string());
    }
    Ok(output.stdout)
}

async fn run_git_coded(
    target: &GitTarget,
    args: &[&str],
    ok_codes: &[i32],
) -> Result<String, String> {
    run_git_coded_bytes(target, args, ok_codes)
        .await
        .map(|stdout| String::from_utf8_lossy(&stdout).into_owned())
}

async fn run_git(target: &GitTarget, args: &[&str]) -> Result<String, String> {
    run_git_coded(target, args, &[]).await
}

async fn run_git_bytes(target: &GitTarget, args: &[&str]) -> Result<Vec<u8>, String> {
    run_git_coded_bytes(target, args, &[]).await
}

async fn run_git_with_input(
    target: &GitTarget,
    args: &[&str],
    input: String,
) -> Result<String, String> {
    let mut command = git_command(target, args);
    command
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped());
    let run = async {
        let mut child = command
            .spawn()
            .map_err(|error| format!("failed to run git: {error}"))?;
        let mut stdin = child
            .stdin
            .take()
            .ok_or_else(|| "failed to open git stdin".to_string())?;
        stdin
            .write_all(input.as_bytes())
            .await
            .map_err(|error| format!("failed to write git stdin: {error}"))?;
        drop(stdin);
        child
            .wait_with_output()
            .await
            .map_err(|error| format!("failed to run git: {error}"))
    };
    let output = tokio::time::timeout(GIT_TIMEOUT, run).await.map_err(|_| {
        format!(
            "git {} timed out after {} seconds",
            args.first().copied().unwrap_or(""),
            GIT_TIMEOUT.as_secs()
        )
    })??;

    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        let first = stderr.lines().next().unwrap_or("git command failed");
        return Err(first.to_string());
    }
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}

fn capped_lines(text: &str) -> Vec<String> {
    text.lines()
        .take(MAX_OUTPUT_LINES)
        .map(|line| line.to_string())
        .collect()
}

// ---------------------------------------------------------------------------
// Blame
// ---------------------------------------------------------------------------

#[derive(Debug, Default, PartialEq, Eq)]
struct BlameResult {
    lines: Vec<String>,
    commits: HashMap<String, CommitInfo>,
}

/// Parse `git blame --porcelain` output. The first block for a commit carries
/// the full header; later blocks for the same commit carry only the sha line,
/// which is exactly why `commits.entry(..).or_insert_with(..)` below must keep
/// the first block rather than overwrite it.  That also makes the parser
/// correct for `--line-porcelain`, where every block is a full header.
fn parse_blame(stdout: &str) -> BlameResult {
    let mut result = BlameResult::default();
    let mut sha = String::new();
    let mut author = String::new();
    let mut email = String::new();
    let mut time: i64 = 0;
    let mut summary = String::new();

    for line in stdout.lines() {
        if line.starts_with('\t') {
            // Content line terminates one header block.
            if !sha.is_empty() {
                result
                    .commits
                    .entry(sha.clone())
                    .or_insert_with(|| CommitInfo {
                        author: author.clone(),
                        email: email.clone(),
                        time,
                        summary: summary.clone(),
                    });
                result.lines.push(sha.clone());
            }
            sha.clear();
            author.clear();
            email.clear();
            time = 0;
            summary.clear();
            continue;
        }
        if let Some(value) = line.strip_prefix("author ") {
            author = value.to_string();
        } else if let Some(value) = line.strip_prefix("author-mail ") {
            email = value
                .trim()
                .trim_start_matches('<')
                .trim_end_matches('>')
                .to_string();
        } else if let Some(value) = line.strip_prefix("author-time ") {
            time = value.trim().parse().unwrap_or(0);
        } else if let Some(value) = line.strip_prefix("summary ") {
            summary = value.to_string();
        } else if sha.is_empty() {
            // Header line: "<sha> <orig> <final> [<group>]".
            let first = line.split_ascii_whitespace().next().unwrap_or("");
            if first.len() == 40 && first.bytes().all(|byte| byte.is_ascii_hexdigit()) {
                sha = first.to_string();
            }
        }
    }
    result
}

async fn handle_blame(
    id: u64,
    path: String,
    target: GitTarget,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    // --porcelain repeats only the sha for a commit already described, where
    // --line-porcelain repeats the whole header block per line: on a file with
    // few distinct commits that is an order of magnitude less stdout to write,
    // read and JSON-decode on Vim's main thread.
    let result = match file_name(&path) {
        Ok(name) => run_git(&target, &["blame", "--porcelain", "--", &name])
            .await
            .map(|stdout| parse_blame(&stdout)),
        Err(message) => Err(message),
    };
    match result {
        Ok(blame) => {
            send_event(
                &tx,
                &Event::Blame {
                    id,
                    path,
                    lines: blame.lines,
                    commits: blame.commits,
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

/// Blame exactly one line.  `-L n,n` lets git stop walking history as soon as
/// that line is attributed, instead of attributing every line in the file to
/// render a single annotation.
async fn handle_blame_line(
    id: u64,
    path: String,
    target: GitTarget,
    lnum: u32,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let range = format!("-L{lnum},{lnum}");
    let result = match file_name(&path) {
        Ok(name) => run_git(&target, &["blame", "--porcelain", &range, "--", &name])
            .await
            .map(|stdout| parse_blame(&stdout)),
        Err(message) => Err(message),
    };
    match result {
        Ok(blame) => {
            let sha = blame.lines.first().cloned().unwrap_or_default();
            let info = blame.commits.get(&sha).cloned().unwrap_or_default();
            send_event(
                &tx,
                &Event::BlameLine {
                    id,
                    path,
                    lnum,
                    sha,
                    author: info.author,
                    email: info.email,
                    time: info.time,
                    summary: info.summary,
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

// ---------------------------------------------------------------------------
// Log
// ---------------------------------------------------------------------------

/// Parse `git log --pretty=format:%H%x1f%an%x1f%at%x1f%s` output.
fn parse_log(stdout: &str) -> Vec<LogEntry> {
    stdout
        .lines()
        .filter_map(|line| {
            let mut fields = line.split('\u{1f}');
            let sha = fields.next()?.trim();
            if sha.len() != 40 || !sha.bytes().all(|byte| byte.is_ascii_hexdigit()) {
                return None;
            }
            let author = fields.next()?.to_string();
            let time = fields.next()?.trim().parse().ok()?;
            let subject = fields.next().unwrap_or("").to_string();
            Some(LogEntry {
                sha: sha.to_string(),
                author,
                time,
                subject,
            })
        })
        .collect()
}

async fn handle_log(
    id: u64,
    path: String,
    target: GitTarget,
    limit: u32,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let limit = if limit == 0 { 200 } else { limit.min(10_000) };
    let count = format!("-n{limit}");
    let result = match file_name(&path) {
        Ok(name) => {
            run_git(
                &target,
                &[
                    "--literal-pathspecs",
                    "log",
                    "--follow",
                    &count,
                    "--pretty=format:%H\u{1f}%an\u{1f}%at\u{1f}%s",
                    "--",
                    &name,
                ],
            )
            .await
        }
        Err(message) => Err(message),
    };
    match result {
        Ok(stdout) => {
            send_event(
                &tx,
                &Event::Log {
                    id,
                    path,
                    entries: parse_log(&stdout),
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

/// Parse `git log --graph` output where each commit line embeds
/// `\u{1f}`-separated fields after the graph prefix.
fn parse_graph_log(stdout: &str) -> Vec<GraphRow> {
    stdout
        .lines()
        .map(|line| {
            let mut fields = line.split('\u{1f}');
            let graph = fields.next().unwrap_or("").to_string();
            match (
                fields.next(),
                fields.next(),
                fields.next(),
                fields.next(),
                fields.next(),
            ) {
                (Some(sha), Some(date), Some(author), Some(refs), Some(subject)) => GraphRow {
                    graph,
                    sha: sha.to_string(),
                    date: date.to_string(),
                    author: author.to_string(),
                    refs: refs.to_string(),
                    subject: subject.to_string(),
                },
                _ => GraphRow {
                    graph,
                    sha: String::new(),
                    date: String::new(),
                    author: String::new(),
                    refs: String::new(),
                    subject: String::new(),
                },
            }
        })
        .collect()
}

async fn handle_graph_log(
    id: u64,
    path: String,
    target: GitTarget,
    limit: u32,
    skip: u32,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let limit = if limit == 0 { 200 } else { limit.min(10_000) };
    let count = format!("-n{limit}");
    let skip_arg = format!("--skip={skip}");
    let result = run_git(
        &target,
        &[
            "log",
            "--graph",
            "--date=short",
            &count,
            &skip_arg,
            "--pretty=format:\u{1f}%h\u{1f}%ad\u{1f}%an\u{1f}%D\u{1f}%s",
        ],
    )
    .await;
    match result {
        Ok(stdout) => {
            send_event(
                &tx,
                &Event::GraphLog {
                    id,
                    path,
                    skip,
                    rows: parse_graph_log(&stdout),
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

// ---------------------------------------------------------------------------
// Show / Cat
// ---------------------------------------------------------------------------

#[derive(Debug, Serialize)]
struct Reference {
    name: String,
    sha: String,
}

fn full_oid(value: &str) -> bool {
    matches!(value.len(), 40 | 64) && value.bytes().all(|b| b.is_ascii_hexdigit())
}

fn parse_reference(line: &str) -> Option<Reference> {
    let mut fields = line.split('\t');
    let name = fields.next()?;
    let direct = fields.next()?;
    let peeled = fields.next()?;
    let sha = direct
        .strip_prefix("commit ")
        .or_else(|| peeled.strip_prefix("commit "))?;
    if !full_oid(sha) || !name.starts_with("refs/") || name.chars().any(char::is_control) {
        return None;
    }
    Some(Reference {
        name: name.to_string(),
        sha: sha.to_string(),
    })
}

// No network, textconv, replacement objects or checkout filters. A ref may
// move after listing. Only immutable object IDs cross the picker boundary.
async fn ref_git(target: &GitTarget, args: &[&str]) -> Result<Vec<u8>, String> {
    let result = tokio::time::timeout(
        GIT_TIMEOUT,
        git_command(target, args)
            .env("GIT_NO_REPLACE_OBJECTS", "1")
            .env("GIT_NO_LAZY_FETCH", "1")
            .env("GIT_ALLOW_PROTOCOL", "")
            .env("GIT_TERMINAL_PROMPT", "0")
            .output(),
    )
    .await
    .map_err(|_| "Git comparison timed out")?
    .map_err(|e| format!("cannot start git: {e}"))?;
    if !result.status.success() {
        return Err("cannot read local Git revision".into());
    }
    Ok(result.stdout)
}

async fn ref_compare(
    id: u64,
    target: &GitTarget,
    path: &str,
    commit: Option<&str>,
) -> Result<Event, String> {
    if target.is_remote() {
        return Err("comparison requires a local repository".into());
    }
    let Some(commit) = commit else {
        let output = ref_git(
            target,
            &[
                "for-each-ref",
                "--sort=-creatordate",
                "--count=1000",
                "--format=%(refname)%09%(objecttype) %(objectname)%09%(*objecttype) %(*objectname)",
                "refs/heads",
                "refs/remotes",
                "refs/tags",
            ],
        )
        .await?;
        let refs = output
            .split(|&b| b == b'\n')
            .filter_map(|line| std::str::from_utf8(line).ok())
            .filter_map(parse_reference)
            .collect();
        return Ok(Event::RefList { id, refs });
    };
    if !full_oid(commit) {
        return Err("expected an exact commit ID".into());
    }
    let name = file_name(path)?;
    let entry = ref_git(
        target,
        &["--literal-pathspecs", "ls-tree", "-lz", commit, "--", &name],
    )
    .await?;
    let entry = std::str::from_utf8(&entry).map_err(|_| "invalid tree entry")?;
    let (metadata, filename) = entry
        .split_once('\t')
        .ok_or("file not present at that revision")?;
    let fields: Vec<_> = metadata.split_whitespace().collect();
    if filename.strip_suffix('\0') != Some(name.as_str())
        || fields.len() != 4
        || !matches!(fields[0], "100644" | "100755")
        || fields[1] != "blob"
        || !full_oid(fields[2])
    {
        return Err("only regular Git files can be compared".into());
    }
    let size = fields[3]
        .parse::<usize>()
        .map_err(|_| "invalid object size")?;
    if size >= MAX_CONTENT_BYTES {
        return Err("file too large to compare".into());
    }
    let output = ref_git(target, &["cat-file", "blob", fields[2]]).await?;
    if output.len() != size || output.contains(&0) {
        return Err("incomplete or binary revision".into());
    }
    let text = std::str::from_utf8(&output).map_err(|_| "comparison requires UTF-8")?;
    let text = text.strip_prefix('\u{feff}').unwrap_or(text);
    let mut lines = Vec::new();
    for line in text.lines() {
        if line.len() >= 20_000 || lines.len() >= 99_999 {
            return Err("revision exceeds display limits".into());
        }
        lines.push(line.to_owned());
    }
    if lines.is_empty() {
        lines.push(String::new());
    }
    Ok(Event::RefFile {
        id,
        lines,
        eol: text.ends_with('\n'),
    })
}

fn validate_rev(rev: &str) -> Result<(), String> {
    if rev.is_empty() || rev.len() > 256 {
        return Err("invalid revision".to_string());
    }
    // Reject values git would parse as options or that smuggle control bytes.
    if rev.starts_with('-') || rev.bytes().any(|byte| byte.is_ascii_control()) {
        return Err(format!("refusing suspicious revision: {rev}"));
    }
    Ok(())
}

async fn handle_show(
    id: u64,
    target: GitTarget,
    rev: String,
    file: Option<String>,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let result = match validate_rev(&rev) {
        Ok(()) => {
            let mut args = vec![
                "--literal-pathspecs",
                "show",
                "--stat",
                "--patch",
                "--date=iso",
                "--pretty=fuller",
                rev.as_str(),
            ];
            let name;
            if let Some(ref file) = file {
                name = match file_name(file) {
                    Ok(name) => name,
                    Err(message) => {
                        send_event(&tx, &Event::Error { id, message }).await;
                        return;
                    }
                };
                args.push("--");
                args.push(&name);
            }
            run_git(&target, &args).await
        }
        Err(message) => Err(message),
    };
    match result {
        Ok(stdout) => {
            send_event(
                &tx,
                &Event::Show {
                    id,
                    lines: capped_lines(&stdout),
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

async fn handle_cat(
    id: u64,
    path: String,
    target: GitTarget,
    rev: String,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let result = async {
        validate_rev(&rev)?;
        let name = file_name(&path)?;
        let prefix = run_git(&target, &["rev-parse", "--show-prefix"]).await?;
        let spec = format!("{}:{}{}", rev, prefix.trim_end_matches('\n'), name);
        run_git(&target, &["show", &spec]).await
    }
    .await;
    match result {
        Ok(stdout) => {
            send_event(
                &tx,
                &Event::Cat {
                    id,
                    lines: capped_lines(&stdout),
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

// ---------------------------------------------------------------------------
// Status
// ---------------------------------------------------------------------------

#[derive(Debug, Default, PartialEq, Eq)]
struct StatusResult {
    branch: String,
    /// Commits the branch is ahead of / behind its upstream. Both stay 0 when
    /// the branch has no upstream, which is also what git reports for a
    /// detached HEAD, so consumers need no separate "unknown" state.
    ahead: i64,
    behind: i64,
    entries: Vec<StatusEntry>,
}

/// Parse `git status --porcelain=v2 --branch -z` output into a branch name, its
/// upstream distance and a changed-file list. With `-z`, every record and path
/// is NUL-terminated and Git never C-quotes a path. Type-2 records therefore
/// occupy two fields: the record ending in the new path, then the old path.
fn parse_status(stdout: &[u8]) -> StatusResult {
    let mut result = StatusResult::default();
    let mut records = stdout.split(|byte| *byte == 0);
    while let Some(record) = records.next() {
        if record.is_empty() {
            continue;
        }
        if let Some(value) = record.strip_prefix(b"# branch.head ") {
            result.branch = String::from_utf8_lossy(value).trim().to_string();
        } else if let Some(value) = record.strip_prefix(b"# branch.ab ") {
            // "+3 -1"; the header is emitted only when an upstream is set.
            for field in String::from_utf8_lossy(value).split_ascii_whitespace() {
                match field.split_at_checked(1) {
                    Some(("+", count)) => result.ahead = count.parse().unwrap_or(0),
                    Some(("-", count)) => result.behind = count.parse().unwrap_or(0),
                    _ => {}
                }
            }
        } else if let Some(record) = record.strip_prefix(b"1 ") {
            // 1 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <path>
            let mut fields = record.splitn(8, |byte| *byte == b' ');
            let xy = String::from_utf8_lossy(fields.next().unwrap_or(b"")).into_owned();
            if let Some(path) = fields.nth(6) {
                result.entries.push(StatusEntry {
                    xy,
                    path: String::from_utf8_lossy(path).into_owned(),
                    orig: None,
                });
            }
        } else if let Some(record) = record.strip_prefix(b"2 ") {
            // 2 <XY> <sub> <mH> <mI> <mW> <hH> <hI> <X><score> <path>\0<origPath>\0
            let mut fields = record.splitn(9, |byte| *byte == b' ');
            let xy = String::from_utf8_lossy(fields.next().unwrap_or(b"")).into_owned();
            let path = fields.nth(7);
            // Consume the original-path field even for a malformed type-2
            // record, or it could be mistaken for the next status record.
            let orig = records.next().filter(|path| !path.is_empty());
            if let Some(path) = path {
                result.entries.push(StatusEntry {
                    xy,
                    path: String::from_utf8_lossy(path).into_owned(),
                    orig: orig.map(|path| String::from_utf8_lossy(path).into_owned()),
                });
            }
        } else if let Some(record) = record.strip_prefix(b"u ") {
            let mut fields = record.splitn(10, |byte| *byte == b' ');
            let xy = String::from_utf8_lossy(fields.next().unwrap_or(b"")).into_owned();
            if let Some(path) = fields.nth(8) {
                result.entries.push(StatusEntry {
                    xy: format!("u{xy}"),
                    path: String::from_utf8_lossy(path).into_owned(),
                    orig: None,
                });
            }
        } else if let Some(path) = record.strip_prefix(b"? ") {
            result.entries.push(StatusEntry {
                xy: "??".to_string(),
                path: String::from_utf8_lossy(path).into_owned(),
                orig: None,
            });
        }
    }
    result
}

// Verify the editor's modified paths against the index. Literal, top-level
// pathspecs work from a subdirectory and never expand a name such as [a].rs.
async fn add_modified_buffers(
    target: &GitTarget,
    paths: &[String],
    status: &mut StatusResult,
) -> Result<(), String> {
    if paths.is_empty() {
        return Ok(());
    }
    if !target.exec.is_empty() || paths.len() > 256 {
        return Err("changed search requires at most 256 local buffers".into());
    }
    let mut specs = Vec::new();
    for path in paths {
        if path.len() > MAX_REQUEST_PATH_BYTES
            || path.contains('\0')
            || path.split('/').any(|part| matches!(part, "" | "." | ".."))
        {
            return Err("invalid repository-relative search path".into());
        }
        specs.push(format!(":(top,literal){path}"));
    }
    let mut args = vec!["ls-files", "--cached", "--full-name", "-z", "--"];
    args.extend(specs.iter().map(String::as_str));
    let tracked = run_git_bytes(target, &args).await?;
    for name in tracked.split(|byte| *byte == 0) {
        if let Some(path) = paths.iter().find(|path| path.as_bytes() == name)
            && !status.entries.iter().any(|entry| entry.path == *path)
        {
            status.entries.push(StatusEntry {
                xy: "buffer".into(),
                path: path.clone(),
                orig: None,
            });
        }
    }
    Ok(())
}

async fn handle_status(
    id: u64,
    path: String,
    grep_buffers: Option<Vec<String>>,
    target: GitTarget,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let result = run_git_bytes(
        &target,
        &[
            "status",
            "--porcelain=v2",
            "--branch",
            if grep_buffers.is_some() {
                "--untracked-files=all"
            } else {
                "--untracked-files=normal"
            },
            "-z",
        ],
    )
    .await;
    match result {
        Ok(stdout) => {
            let mut status = parse_status(&stdout);
            if let Some(paths) = grep_buffers {
                // Lossy path conversion can silently redirect a search to a
                // different file on disk. Refuse the whole ambiguous set.
                if std::str::from_utf8(&stdout).is_err() || status.entries.len() > 256 {
                    let message = "changed search requires at most 256 UTF-8 paths".to_string();
                    send_event(&tx, &Event::Error { id, message }).await;
                    return;
                }
                if let Err(message) = add_modified_buffers(&target, &paths, &mut status).await {
                    send_event(&tx, &Event::Error { id, message }).await;
                    return;
                }
            }
            // The entries are repository-relative, so a client that wants to
            // open one needs the root.  It used to run its own `git rev-parse`
            // for that, which cannot work when the repository is elsewhere;
            // best effort, an empty root means "work it out yourself".
            let root = run_git(&target, &["rev-parse", "--show-toplevel"])
                .await
                .map(|root| root.trim_end_matches('\n').to_string())
                .unwrap_or_default();
            send_event(
                &tx,
                &Event::Status {
                    id,
                    path,
                    root,
                    branch: status.branch,
                    ahead: status.ahead,
                    behind: status.behind,
                    entries: status.entries,
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

/// Parse `git rev-list --count --left-right <upstream>...HEAD`, which prints
/// "<behind>\t<ahead>" -- left is the upstream side.
fn parse_left_right(stdout: &str) -> (i64, i64) {
    let mut fields = stdout.split_ascii_whitespace();
    let behind = fields
        .next()
        .and_then(|value| value.parse().ok())
        .unwrap_or(0);
    let ahead = fields
        .next()
        .and_then(|value| value.parse().ok())
        .unwrap_or(0);
    (ahead, behind)
}

/// The parts of a git directory whose (size, mtime) answer "did anything
/// happen in this repository". `index` covers `git add`/`reset` and the
/// checkout that rewrites it; `HEAD`, `refs/heads` and `packed-refs` cover
/// branch switches and ref updates (git renames a lock file into place, which
/// moves the containing directory's mtime); `logs/HEAD` moves on every HEAD
/// update, which is what a commit or a rebase looks like from outside; and
/// `MERGE_HEAD` appears and disappears around a merge or a conflict.
///
/// Deliberately not the worktree: walking it is what makes file watchers
/// expensive, and every worktree change a user makes arrives through Vim's own
/// events anyway. This exists for the changes made *behind* Vim's back, and
/// all of those go through the git directory.
const WATCHED_GIT_PATHS: [&str; 6] = [
    "HEAD",
    "index",
    "packed-refs",
    "refs/heads",
    "logs/HEAD",
    "MERGE_HEAD",
];
const MAX_WATCHED_REPOSITORIES: usize = 32;
const MIN_WATCH_INTERVAL_MS: u64 = 200;
const DEFAULT_WATCH_INTERVAL_MS: u64 = 2000;

async fn repository_fingerprint(git_dir: &Path) -> Vec<(u64, u128)> {
    let mut marks = Vec::with_capacity(WATCHED_GIT_PATHS.len());
    for name in WATCHED_GIT_PATHS {
        // A missing path is a state too (no MERGE_HEAD is the normal case), so
        // it gets a fingerprint of its own rather than being skipped.
        marks.push(match tokio::fs::metadata(git_dir.join(name)).await {
            Ok(meta) => {
                let mtime = meta
                    .modified()
                    .ok()
                    .and_then(|when| when.duration_since(std::time::UNIX_EPOCH).ok())
                    .map(|since| since.as_nanos())
                    .unwrap_or(0);
                (meta.len(), mtime)
            }
            Err(_) => (0, 0),
        });
    }
    marks
}

/// Poll one repository until the client goes away. Polling rather than inotify
/// keeps the dependency list at serde plus tokio and behaves the same on every
/// platform; the cost is a handful of stats per interval per repository.
async fn watch_repository(root: String, git_dir: PathBuf, interval: Duration, tx: EventTx) {
    let mut previous = repository_fingerprint(&git_dir).await;
    loop {
        tokio::time::sleep(interval).await;
        if tx.is_closed() {
            return;
        }
        let current = repository_fingerprint(&git_dir).await;
        if current != previous {
            previous = current;
            send_event(
                &tx,
                &Event::RepoChange {
                    id: 0,
                    path: root.clone(),
                },
            )
            .await;
        }
    }
}

async fn handle_watch(
    id: u64,
    target: GitTarget,
    interval_ms: Option<u64>,
    watched: Arc<std::sync::Mutex<HashSet<String>>>,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    if target.is_remote() {
        // The fingerprint below stats the git directory with the local
        // filesystem, which for a repository on another machine is a constant
        // "nothing there" -- a watch would be acknowledged and never fire.
        // Polling it through the prefix instead would cost one SSH round trip
        // per repository per interval for as long as the daemon lives, and a
        // connection that goes away would leave those pollers stalling; the
        // client already refreshes remote buffers on FocusGained, ShellCmdPost
        // and SimpleRemote's own change events, so say so and let it treat the
        // refusal as final rather than pay that.
        send_event(
            &tx,
            &Event::Error {
                id,
                message: "repository watch is unavailable for remote workspaces".to_string(),
            },
        )
        .await;
        return;
    }
    let root = match run_git(&target, &["rev-parse", "--show-toplevel"]).await {
        Ok(root) => root.trim().to_string(),
        Err(message) => {
            send_event(&tx, &Event::Error { id, message }).await;
            return;
        }
    };
    let git_dir = match run_git(&target, &["rev-parse", "--absolute-git-dir"]).await {
        Ok(git_dir) => PathBuf::from(git_dir.trim()),
        Err(message) => {
            send_event(&tx, &Event::Error { id, message }).await;
            return;
        }
    };
    let interval_ms = interval_ms
        .unwrap_or(DEFAULT_WATCH_INTERVAL_MS)
        .max(MIN_WATCH_INTERVAL_MS);
    // Decide under the lock and act outside it: the guard is not Send, and
    // everything below this point awaits.
    let (fresh, full) = {
        let mut watched = match watched.lock() {
            Ok(watched) => watched,
            Err(poisoned) => poisoned.into_inner(),
        };
        if !watched.contains(&root) && watched.len() >= MAX_WATCHED_REPOSITORIES {
            (false, true)
        } else {
            (watched.insert(root.clone()), false)
        }
    };
    if full {
        send_event(
            &tx,
            &Event::Error {
                id,
                message: format!("already watching {MAX_WATCHED_REPOSITORIES} repositories"),
            },
        )
        .await;
        return;
    }
    send_event(
        &tx,
        &Event::Watch {
            id,
            path: root.clone(),
            interval_ms,
        },
    )
    .await;
    if fresh {
        tokio::spawn(watch_repository(
            root,
            git_dir,
            Duration::from_millis(interval_ms),
            tx,
        ));
    }
}

async fn handle_branch(
    id: u64,
    path: String,
    target: GitTarget,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    // symbolic-ref reads one ref and nothing else; `git status --branch` would
    // walk the whole worktree for data the statusline never shows.  It is also
    // the only form that answers on an unborn branch, where `rev-parse HEAD`
    // fails outright.
    let head = match run_git(&target, &["symbolic-ref", "--quiet", "--short", "HEAD"]).await {
        Ok(name) => name.trim().to_string(),
        // Detached HEAD: name the commit, the way git's own prompt does.
        Err(_) => match run_git(&target, &["rev-parse", "--short", "HEAD"]).await {
            Ok(sha) => sha.trim().to_string(),
            Err(message) => {
                send_event(&tx, &Event::Error { id, message }).await;
                return;
            }
        },
    };
    // A branch without an upstream is the common case, not an error: report a
    // distance of zero rather than failing the whole summary.
    let (ahead, behind) = match run_git(
        &target,
        &["rev-list", "--count", "--left-right", "@{upstream}...HEAD"],
    )
    .await
    {
        Ok(counts) => parse_left_right(&counts),
        Err(_) => (0, 0),
    };
    send_event(
        &tx,
        &Event::Branch {
            id,
            path,
            head,
            ahead,
            behind,
        },
    )
    .await;
}

// ---------------------------------------------------------------------------
// Hunks (working tree vs index) and hunk staging / reverting
// ---------------------------------------------------------------------------

// These diffs name exact files (including hunk mutations), never user patterns.
// Use Git's global argv flag, not an environment variable: remote exec prefixes
// must carry the same semantics to the Git process on the other machine.
const DIFF_ARGS: [&str; 5] = [
    "--literal-pathspecs",
    "diff",
    "--no-color",
    "--no-ext-diff",
    "--unified=0",
];

/// Parse one `@@ -old_start[,old_count] +new_start[,new_count] @@` header.
fn parse_hunk_header(line: &str) -> Option<(u32, u32, u32, u32)> {
    let parse_range = |text: &str| -> Option<(u32, u32)> {
        match text.split_once(',') {
            Some((start, count)) => Some((start.parse().ok()?, count.parse().ok()?)),
            None => Some((text.parse().ok()?, 1)),
        }
    };
    let rest = line.strip_prefix("@@ -")?;
    let (old_part, rest) = rest.split_once(" +")?;
    let (new_part, _) = rest.split_once(" @@")?;
    let (old_start, old_count) = parse_range(old_part)?;
    let (new_start, new_count) = parse_range(new_part)?;
    Some((old_start, old_count, new_start, new_count))
}

/// Parse `git diff -U0` output for one file into hunks. File header lines are
/// dropped; each hunk keeps its `@@` header plus body for previews.
fn parse_hunks(stdout: &str) -> Vec<Hunk> {
    let mut hunks: Vec<Hunk> = Vec::new();
    for line in stdout.lines() {
        if line.starts_with("@@ ") {
            if let Some((old_start, old_count, new_start, new_count)) = parse_hunk_header(line) {
                hunks.push(Hunk {
                    old_start,
                    old_count,
                    new_start,
                    new_count,
                    lines: vec![line.to_string()],
                });
            }
        } else if let Some(hunk) = hunks.last_mut()
            && (line.starts_with('-') || line.starts_with('+') || line.starts_with('\\'))
        {
            hunk.lines.push(line.to_string());
        }
    }
    hunks
}

/// Whether the hunk's post-image overlaps the buffer lines `first..=last`.
/// Pure deletions have no post-image lines at all, so they anchor on the line
/// the sign sits on (`new_start`, clamped to 1).
fn hunk_intersects(new_start: u32, new_count: u32, first: u32, last: u32) -> bool {
    if new_count == 0 {
        let anchor = new_start.max(1);
        anchor >= first && anchor <= last
    } else {
        new_start <= last && new_start + new_count > first
    }
}

/// Whether the hunk's post-image covers `lnum`: the one-line case of
/// `hunk_intersects`, kept so the coverage rule can be pinned on its own.
#[cfg(test)]
fn hunk_covers(new_start: u32, new_count: u32, lnum: u32) -> bool {
    hunk_intersects(new_start, new_count, lnum, lnum)
}

/// Rewrite a hunk header so a subset of a diff applies on its own. In a
/// multi-hunk diff each range is only absolute for its own side; `git apply`
/// derives insertion points from the *target* side, so rebase the other range
/// onto it. Forward application targets the index (old side), reverse the
/// working tree (new side).
///
/// `delta` is the net line growth already contributed by the kept hunks above
/// this one: the non-target side describes the file *after* those hunks land,
/// so its start slides by that much. It is zero for a lone hunk, and that is
/// the only case that existed before hunk ranges.
fn lone_hunk_header(
    old_start: u32,
    old_count: u32,
    new_start: u32,
    new_count: u32,
    revert: bool,
    delta: i64,
) -> String {
    // The rebased side can legitimately be pushed to 0 (an insertion at the
    // top of the file is "@@ -0,0"), never below it.
    let shift = |base: u32| -> u32 { (base as i64 + delta).max(0) as u32 };
    if revert {
        let old_start = shift(if new_count == 0 {
            new_start + 1
        } else if old_count == 0 {
            new_start.saturating_sub(1)
        } else {
            new_start
        });
        format!("@@ -{old_start},{old_count} +{new_start},{new_count} @@")
    } else {
        let new_start = shift(if old_count == 0 {
            old_start + 1
        } else if new_count == 0 {
            old_start.saturating_sub(1)
        } else {
            old_start
        });
        format!("@@ -{old_start},{old_count} +{new_start},{new_count} @@")
    }
}

/// Build a minimal patch (file header plus every hunk whose post-image
/// overlaps buffer lines `first..=last`) from `git diff -U0` output.
///
/// The kept hunks go into one patch rather than being applied one process at a
/// time: `git apply` is all-or-nothing, so a range that cannot apply cleanly
/// leaves the index exactly as it was instead of half staged.
fn extract_hunk_patches(stdout: &str, first: u32, last: u32, revert: bool) -> Option<String> {
    let mut header: Vec<&str> = Vec::new();
    let mut kept: Vec<String> = Vec::new();
    let mut current: Vec<String> = Vec::new();
    let mut in_header = true;
    let mut keep = false;
    let mut delta: i64 = 0;
    // Diff records are LF-delimited, but a trailing CR on a +/- body record
    // belongs to the file content. str::lines() removes CRLF and silently
    // changes the patch bytes, making CRLF staging/reverting fail (or match
    // the wrong bytes). Preserve CR and no-final-newline markers verbatim.
    for line in stdout.split_terminator('\n') {
        if line.starts_with("@@ ") {
            in_header = false;
            if keep {
                kept.append(&mut current);
            }
            current.clear();
            keep = false;
            if let Some((old_start, old_count, new_start, new_count)) = parse_hunk_header(line) {
                keep = hunk_intersects(new_start, new_count, first, last);
                if keep {
                    current.push(lone_hunk_header(
                        old_start, old_count, new_start, new_count, revert, delta,
                    ));
                    delta += if revert {
                        old_count as i64 - new_count as i64
                    } else {
                        new_count as i64 - old_count as i64
                    };
                }
            }
        } else if in_header {
            header.push(line);
        } else if keep {
            current.push(line.to_string());
        }
    }
    if keep {
        kept.append(&mut current);
    }
    if kept.is_empty() || header.is_empty() {
        return None;
    }
    let mut patch = header.join("\n");
    patch.push('\n');
    patch.push_str(&kept.join("\n"));
    patch.push('\n');
    Some(patch)
}

#[cfg(test)]
fn extract_hunk_patch(stdout: &str, lnum: u32, revert: bool) -> Option<String> {
    extract_hunk_patches(stdout, lnum, lnum, revert)
}

async fn disk_hunk_diff(path: &str, target: &GitTarget) -> Result<String, String> {
    let name = file_name(path)?;
    let mut args: Vec<&str> = DIFF_ARGS.to_vec();
    args.extend(["--", name.as_str()]);
    run_git(target, &args).await
}

/// Diff unsaved buffer contents against the index: materialize both sides as
/// temp files and let `git diff --no-index` produce the hunks. Exit code 1
/// just means the files differ.
/// Private scratch directory for one live diff, created with mode 0700 and
/// removed again as soon as that diff is done.
///
/// These files used to live at `$TMPDIR/simplegit-<pid>-<id>.buffer`, written
/// with plain `fs::write`: the pid is public and request ids increment, so the
/// path was predictable, `write` follows a symlink an attacker pre-created at
/// it, and on a shared /tmp the unsaved buffer contents landed in a
/// world-readable file on every keystroke burst.
///
/// The directory is per request rather than per daemon on purpose.  A daemon
/// is always stopped by a signal -- simplecore sends SIGTERM and escalates to
/// SIGKILL -- so cleanup that only runs on the way out of `main` never runs at
/// all, and a directory created once per process leaked one empty 0700
/// directory per Vim session, per `:SimpleGitRestart` and per daemon crash.
/// Creating and reaping it around the diff that needs it keeps the lifetime
/// inside the request, where it can actually be observed to happen.
fn create_scratch_dir(base: &Path) -> Result<PathBuf, String> {
    let pid = std::process::id();
    // mkdtemp by hand: the daemon has no random-number dependency, and a
    // nanosecond clock plus create()'s exclusivity is enough -- an attacker
    // who wins the guess only causes one retry, never a reused directory.
    for attempt in 0..64u32 {
        let nonce = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map(|since| since.subsec_nanos())
            .unwrap_or(0)
            ^ attempt.wrapping_mul(0x9E37_79B9);
        let candidate = base.join(format!("simplegit-{pid}-{nonce:08x}"));
        let mut builder = std::fs::DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            builder.mode(0o700);
        }
        match builder.create(&candidate) {
            Ok(()) => return Ok(candidate),
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(error) => return Err(format!("failed to create temp directory: {error}")),
        }
    }
    Err("failed to create a private temp directory".to_string())
}

/// Write one scratch file that only this user can read.  `create_new` refuses
/// an existing path, so a symlink planted at it is an error rather than a
/// write through to whatever it points at.
async fn write_private(path: &Path, contents: &str) -> Result<(), String> {
    let mut options = tokio::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    options.mode(0o600);
    let mut file = options
        .open(path)
        .await
        .map_err(|error| format!("failed to write temp file: {error}"))?;
    file.write_all(contents.as_bytes())
        .await
        .map_err(|error| format!("failed to write temp file: {error}"))?;
    file.flush()
        .await
        .map_err(|error| format!("failed to write temp file: {error}"))
}

async fn buffer_hunk_diff(
    id: u64,
    path: &str,
    target: &GitTarget,
    content: &str,
) -> Result<String, String> {
    buffer_hunk_diff_in(&std::env::temp_dir(), id, path, target, content).await
}

/// `base` is where the private scratch directory is created; only the tests
/// pass anything other than the system temp directory, so that they can assert
/// on what a live diff leaves behind without racing every other test.
///
/// The index side is read through `target` -- for a remote repository that is
/// where the index is -- and both sides are then materialised *here*, so the
/// `diff --no-index` over the two scratch files is always local git: the files
/// exist on this machine only, and shipping the buffer text across for every
/// keystroke burst would be the wrong trade anyway.
async fn buffer_hunk_diff_in(
    base: &Path,
    id: u64,
    path: &str,
    target: &GitTarget,
    content: &str,
) -> Result<String, String> {
    if content.len() > MAX_CONTENT_BYTES {
        return Err("buffer too large for a live diff".to_string());
    }
    let name = file_name(path)?;
    let prefix = run_git(target, &["rev-parse", "--show-prefix"]).await?;
    let spec = format!(":{}{}", prefix.trim_end_matches('\n'), name);
    let index_text = run_git(target, &["show", &spec]).await?;

    let scratch = create_scratch_dir(base)?;
    let index_file = scratch.join(format!("{id}.index"));
    let buffer_file = scratch.join(format!("{id}.buffer"));
    let write = async {
        write_private(&index_file, &index_text).await?;
        write_private(&buffer_file, content).await
    }
    .await;
    let diff = match write {
        Ok(()) => {
            let mut args: Vec<&str> = DIFF_ARGS.to_vec();
            args.push("--no-index");
            args.push("--");
            let index_arg = index_file.to_string_lossy().into_owned();
            let buffer_arg = buffer_file.to_string_lossy().into_owned();
            args.push(&index_arg);
            args.push(&buffer_arg);
            // Local git in the repository directory when that is where we
            // are, so its diff configuration still applies; a remote
            // repository has no local directory to run in, so the scratch
            // directory stands in.
            let local = if target.is_remote() {
                GitTarget::local(scratch.clone())
            } else {
                GitTarget::local(target.dir.clone())
            };
            run_git_coded(&local, &args, &[1]).await
        }
        Err(message) => Err(message),
    };
    let _ = tokio::fs::remove_file(&index_file).await;
    let _ = tokio::fs::remove_file(&buffer_file).await;
    // The directory goes with them: this is the only moment at which the
    // daemon is guaranteed to still be running.
    let _ = tokio::fs::remove_dir(&scratch).await;
    diff
}

async fn handle_hunks(
    id: u64,
    path: String,
    target: GitTarget,
    content: Option<String>,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let result = match content {
        Some(text) => buffer_hunk_diff(id, &path, &target, &text).await,
        None => disk_hunk_diff(&path, &target).await,
    };
    match result {
        Ok(stdout) => {
            send_event(
                &tx,
                &Event::Hunks {
                    id,
                    path,
                    hunks: parse_hunks(&stdout),
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

async fn handle_file_op(
    id: u64,
    path: String,
    target: GitTarget,
    op: String,
    file: String,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let result = async {
        let args = file_op_args(&op, &file)?;
        run_git(&target, &args).await
    }
    .await;
    match result {
        Ok(_) => send_event(&tx, &Event::FileOp { id, op, path }).await,
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

fn file_op_args<'a>(op: &str, file: &'a str) -> Result<Vec<&'a str>, String> {
    // `--` ends option parsing, but does not disable wildcard/pathspec magic.
    // Single-file operations must treat the exact status path literally.
    match op {
        "add" => Ok(vec!["--literal-pathspecs", "add", "--", file]),
        "reset" => Ok(vec!["--literal-pathspecs", "reset", "-q", "--", file]),
        // The top pathspec makes the meaning independent of the directory the
        // current buffer happens to live in. `--all` includes removals too.
        "add_all" => Ok(vec!["add", "--all", "--", ":/"]),
        "reset_all" => Ok(vec!["reset", "-q", "--", ":/"]),
        _ => Err(format!("unsupported file operation: {op}")),
    }
}

async fn handle_commit_message(
    id: u64,
    path: String,
    target: GitTarget,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    match run_git(&target, &["log", "-1", "--pretty=%B"]).await {
        Ok(text) => {
            let lines = text
                .trim_end()
                .lines()
                .map(|line| line.to_string())
                .collect::<Vec<_>>();
            send_event(&tx, &Event::CommitMessage { id, path, lines }).await
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

async fn handle_commit(
    id: u64,
    path: String,
    target: GitTarget,
    message: String,
    amend: bool,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let result = async {
        if message.trim().is_empty() {
            return Err("empty commit message; nothing committed".to_string());
        }
        // -F - reads the message from stdin, so newlines and quotes survive
        // untouched. --cleanup=strip drops comment lines and trailing blanks
        // the same way git's own editor flow does.
        let mut args: Vec<&str> = vec!["commit", "--cleanup=strip", "-F", "-"];
        if amend {
            args.push("--amend");
        }
        let summary = run_git_with_input(&target, &args, message).await?;

        // Report what actually landed rather than echoing back the request.
        let sha = run_git(&target, &["rev-parse", "--short", "HEAD"])
            .await
            .unwrap_or_default()
            .trim()
            .to_string();
        let subject = run_git(&target, &["log", "-1", "--pretty=%s"])
            .await
            .unwrap_or_default()
            .trim()
            .to_string();
        Ok((sha, subject, summary.trim().to_string()))
    }
    .await;
    match result {
        Ok((sha, subject, summary)) => {
            send_event(
                &tx,
                &Event::Commit {
                    id,
                    path,
                    sha,
                    subject,
                    summary,
                },
            )
            .await
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

/// `range` is the buffer line range `(lnum, last_lnum)` the hunks are picked
/// from.
async fn handle_hunk_op(
    id: u64,
    path: String,
    target: GitTarget,
    range: (u32, u32),
    revert: bool,
    tx: EventTx,
    _permit: OwnedSemaphorePermit,
) {
    let (lnum, last_lnum) = range;
    let result = async {
        let name = file_name(&path)?;
        let mut args: Vec<&str> = DIFF_ARGS.to_vec();
        args.extend(["--", name.as_str()]);
        let diff = run_git(&target, &args).await?;
        let patch = extract_hunk_patches(&diff, lnum, last_lnum, revert).ok_or_else(|| {
            if last_lnum > lnum {
                "no hunk in the selected range".to_string()
            } else {
                "no hunk under cursor".to_string()
            }
        })?;
        // Patch paths are repository-relative; apply from the root so hunks in
        // any subdirectory resolve.
        let root = run_git(&target, &["rev-parse", "--show-toplevel"]).await?;
        let root = target.with_dir(PathBuf::from(root.trim_end_matches('\n')));
        let apply: &[&str] = if revert {
            &[
                "apply",
                "--reverse",
                "--unidiff-zero",
                "--whitespace=nowarn",
            ]
        } else {
            &["apply", "--cached", "--unidiff-zero", "--whitespace=nowarn"]
        };
        run_git_with_input(&root, apply, patch).await
    }
    .await;
    match result {
        Ok(_) => {
            send_event(
                &tx,
                &Event::HunkOp {
                    id,
                    action: if revert { "undo" } else { "stage" },
                    path,
                },
            )
            .await;
        }
        Err(message) => send_event(&tx, &Event::Error { id, message }).await,
    }
}

// ---------------------------------------------------------------------------
// Request loop
// ---------------------------------------------------------------------------

fn validate_request_path(path: &str) -> Result<(), String> {
    if path.trim().is_empty() {
        return Err("request path must not be empty".to_string());
    }
    if path.len() > MAX_REQUEST_PATH_BYTES {
        return Err(format!(
            "request path exceeds {MAX_REQUEST_PATH_BYTES} bytes"
        ));
    }
    if path.contains('\0') {
        return Err("request path must not contain NUL".to_string());
    }
    Ok(())
}

/// The same bounds for the argv prefix and the explicit working directory:
/// each element is one argv entry, so a NUL could not even be passed to exec,
/// and a prefix longer than sixteen words is nobody's transport.
fn validate_request_target(exec: &[String], cwd: Option<&str>) -> Result<(), String> {
    if exec.len() > MAX_EXEC_PREFIX_ELEMENTS {
        return Err(format!(
            "exec prefix exceeds {MAX_EXEC_PREFIX_ELEMENTS} elements"
        ));
    }
    for element in exec {
        if element.is_empty() {
            return Err("exec prefix element must not be empty".to_string());
        }
        if element.len() > MAX_REQUEST_PATH_BYTES {
            return Err(format!(
                "exec prefix element exceeds {MAX_REQUEST_PATH_BYTES} bytes"
            ));
        }
        if element.contains('\0') {
            return Err("exec prefix element must not contain NUL".to_string());
        }
    }
    match cwd {
        Some(cwd) => {
            validate_request_path(cwd).map_err(|message| message.replace("request path", "cwd"))?
        }
        // Without a prefix the directory is derived from `path` as it always
        // was.  With one it cannot be: the daemon would have to ask its own
        // filesystem about a path that lives on another machine, and the
        // answer -- "not a directory, so take the parent" -- is silently one
        // level off for every repository-wide request.  Fail closed instead.
        None if !exec.is_empty() => {
            return Err("an exec prefix requires an explicit cwd".to_string());
        }
        None => {}
    }
    Ok(())
}

async fn report_request_completion(result: Result<(), JoinError>, tx: &EventTx) {
    if let Err(error) = result {
        send_event(
            tx,
            &Event::Error {
                id: 0,
                message: format!("git request task failed: {error}"),
            },
        )
        .await;
    }
}

async fn run_index_mutations(
    mut rx: tokio::sync::mpsc::Receiver<IndexMutation>,
    tx: EventTx,
    git_limiter: Arc<Semaphore>,
) {
    while let Some(mutation) = rx.recv().await {
        let id = mutation.id();
        let permit = match git_limiter.clone().acquire_owned().await {
            Ok(permit) => permit,
            Err(error) => {
                send_event(
                    &tx,
                    &Event::Error {
                        id,
                        message: format!("git request limiter unavailable: {error}"),
                    },
                )
                .await;
                continue;
            }
        };
        match mutation {
            IndexMutation::HunkStage {
                id,
                path,
                target,
                lnum,
                last_lnum,
            } => {
                handle_hunk_op(
                    id,
                    path,
                    target,
                    (lnum, last_lnum),
                    false,
                    tx.clone(),
                    permit,
                )
                .await;
            }
            IndexMutation::HunkUndo {
                id,
                path,
                target,
                lnum,
                last_lnum,
            } => {
                handle_hunk_op(
                    id,
                    path,
                    target,
                    (lnum, last_lnum),
                    true,
                    tx.clone(),
                    permit,
                )
                .await;
            }
            IndexMutation::FileOp {
                id,
                path,
                target,
                op,
                file,
            } => {
                handle_file_op(id, path, target, op, file, tx.clone(), permit).await;
            }
            IndexMutation::Commit {
                id,
                path,
                target,
                message,
                amend,
            } => {
                handle_commit(id, path, target, message, amend, tx.clone(), permit).await;
            }
            #[cfg(test)]
            IndexMutation::Probe {
                id,
                delay_ms,
                observed,
            } => {
                tokio::time::sleep(Duration::from_millis(delay_ms)).await;
                observed.lock().unwrap().push(id);
                drop(permit);
            }
        }
    }
}

fn finish_request_line(mut bytes: Vec<u8>, too_long: bool) -> Result<String, String> {
    if bytes.last() == Some(&b'\r') {
        bytes.pop();
    }
    if too_long || bytes.len() > MAX_REQUEST_LINE_BYTES {
        return Err(format!(
            "request line exceeds {MAX_REQUEST_LINE_BYTES} bytes"
        ));
    }
    String::from_utf8(bytes).map_err(|_| "request line is not valid UTF-8".to_string())
}

async fn read_request_line<R>(
    reader: &mut BufReader<R>,
) -> io::Result<Option<Result<String, String>>>
where
    R: AsyncRead + Unpin,
{
    let mut bytes = Vec::new();
    let mut too_long = false;

    loop {
        let available = reader.fill_buf().await?;
        if available.is_empty() {
            return if bytes.is_empty() && !too_long {
                Ok(None)
            } else {
                Ok(Some(finish_request_line(bytes, too_long)))
            };
        }

        let newline = available.iter().position(|byte| *byte == b'\n');
        let content_len = newline.unwrap_or(available.len());
        let consumed = newline.map_or(available.len(), |position| position + 1);

        if !too_long {
            // Keep one framing byte until the record ends.  A terminal CR in
            // CRLF is not part of the JSONL payload's documented size limit.
            if bytes.len().saturating_add(content_len) > MAX_REQUEST_LINE_BYTES.saturating_add(1) {
                too_long = true;
                bytes.clear();
            } else {
                bytes.extend_from_slice(&available[..content_len]);
            }
        }
        reader.consume(consumed);

        if newline.is_some() {
            return Ok(Some(finish_request_line(bytes, too_long)));
        }
    }
}

/// The path a request names plus the exec/cwd pair that decides where its git
/// runs, borrowed from the request for validation.
struct Located<'a> {
    path: &'a str,
    exec: &'a [String],
    cwd: Option<&'a str>,
}

/// The request id plus, for every request that names a path, where it points.
fn request_id_and_path(req: &Request) -> (u64, Option<Located<'_>>) {
    macro_rules! target {
        ($id:expr, $path:expr, $exec:expr, $cwd:expr) => {
            (
                *$id,
                Some(Located {
                    path: $path.as_str(),
                    exec: $exec.as_slice(),
                    cwd: $cwd.as_deref(),
                }),
            )
        };
    }
    match req {
        Request::Version { id } => (*id, None),
        Request::Blame {
            id,
            path,
            exec,
            cwd,
        } => target!(id, path, exec, cwd),
        Request::BlameLine {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::Log {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::RefCompare {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::GraphLog {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::Show {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::Cat {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::Status {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::Branch {
            id,
            path,
            exec,
            cwd,
        } => target!(id, path, exec, cwd),
        Request::Hunks {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::Stage {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::Undo {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::FileOp {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::Commit {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
        Request::CommitMessage {
            id,
            path,
            exec,
            cwd,
        } => target!(id, path, exec, cwd),
        Request::Watch {
            id,
            path,
            exec,
            cwd,
            ..
        } => target!(id, path, exec, cwd),
    }
}

/// Counts the prefixed requests waiting for or holding a remote permit, so a
/// stalled connection is refused new work instead of queueing it forever.
struct RemoteQueueSlot(Arc<std::sync::atomic::AtomicUsize>);

impl RemoteQueueSlot {
    fn try_take(counter: &Arc<std::sync::atomic::AtomicUsize>) -> Option<Self> {
        use std::sync::atomic::Ordering;
        let mut current = counter.load(Ordering::Acquire);
        loop {
            if current >= MAX_QUEUED_REMOTE_GIT_REQUESTS {
                return None;
            }
            match counter.compare_exchange_weak(
                current,
                current + 1,
                Ordering::AcqRel,
                Ordering::Acquire,
            ) {
                Ok(_) => return Some(Self(counter.clone())),
                Err(observed) => current = observed,
            }
        }
    }
}

impl Drop for RemoteQueueSlot {
    fn drop(&mut self) {
        self.0.fetch_sub(1, std::sync::atomic::Ordering::AcqRel);
    }
}

/// Which pool a request draws its permit from, and how.
///
/// Local requests take their permit *before* being spawned, exactly as they
/// always did: the read loop pauses when four are in flight, which is the
/// back-pressure that keeps a burst of cursor movement from forking a hundred
/// gits.  A remote request must not pause that loop -- one SSH session that
/// has hung would then stall every local repository behind it -- so it is
/// spawned first and takes a permit from its own, smaller pool inside the
/// task.  What may wait for that pool is bounded by [`RemoteQueueSlot`].
struct GitPools {
    local: Arc<Semaphore>,
    remote: Arc<Semaphore>,
    remote_queued: Arc<std::sync::atomic::AtomicUsize>,
}

impl GitPools {
    fn new() -> Self {
        Self {
            local: Arc::new(Semaphore::new(MAX_CONCURRENT_GIT_REQUESTS)),
            remote: Arc::new(Semaphore::new(MAX_CONCURRENT_REMOTE_GIT_REQUESTS)),
            remote_queued: Arc::new(std::sync::atomic::AtomicUsize::new(0)),
        }
    }

    /// Run `handler` with a permit from the local or the remote pool.
    async fn spawn<F, Fut>(
        &self,
        requests: &mut JoinSet<()>,
        id: u64,
        remote: bool,
        tx: EventTx,
        handler: F,
    ) where
        F: FnOnce(OwnedSemaphorePermit) -> Fut + Send + 'static,
        Fut: std::future::Future<Output = ()> + Send + 'static,
    {
        if !remote {
            let permit = self.local.clone().acquire_owned().await.unwrap();
            requests.spawn(handler(permit));
            return;
        }
        let Some(slot) = RemoteQueueSlot::try_take(&self.remote_queued) else {
            send_event(
                &tx,
                &Event::Error {
                    id,
                    message: format!(
                        "remote git is busy: {MAX_QUEUED_REMOTE_GIT_REQUESTS} requests already waiting"
                    ),
                },
            )
            .await;
            return;
        };
        let pool = self.remote.clone();
        requests.spawn(async move {
            let _slot = slot;
            let permit = pool.acquire_owned().await.unwrap();
            handler(permit).await;
        });
    }
}

async fn run<R, W>(input: R, output: W) -> io::Result<()>
where
    R: AsyncRead + Unpin,
    W: AsyncWrite + Unpin + Send + 'static,
{
    let mut input = BufReader::new(input);

    let (out_sender, out_rx) = tokio::sync::mpsc::channel::<String>(1024);
    let out_tx = EventTx::new(out_sender);
    let writer = tokio::spawn(stdout_writer(output, out_rx));
    let pools = GitPools::new();
    // Two index lanes, one per machine class: mutations of a local index and
    // of a remote one cannot race each other for the same index.lock, and a
    // remote commit waiting on a slow connection has no business holding up a
    // local `git add`.  Each lane stays FIFO within itself.
    let (index_tx, index_rx) =
        tokio::sync::mpsc::channel::<IndexMutation>(MAX_PENDING_INDEX_MUTATIONS);
    let index_worker = tokio::spawn(run_index_mutations(
        index_rx,
        out_tx.clone(),
        pools.local.clone(),
    ));
    let (remote_index_tx, remote_index_rx) =
        tokio::sync::mpsc::channel::<IndexMutation>(MAX_PENDING_INDEX_MUTATIONS);
    let remote_index_worker = tokio::spawn(run_index_mutations(
        remote_index_rx,
        out_tx.clone(),
        pools.remote.clone(),
    ));
    let mut requests = JoinSet::new();
    let mut input_error = None;
    // Repositories already being polled, so a second `watch` for the same root
    // -- one arrives per repository per Vim session, and every restart repeats
    // them -- acknowledges instead of spawning another poller.
    let watched_repositories: Arc<std::sync::Mutex<HashSet<String>>> =
        Arc::new(std::sync::Mutex::new(HashSet::new()));

    loop {
        // A stalled session has no one left to answer.  Waiting on the stall
        // alongside the next request line is what stops the loop from blocking
        // on a client that has stopped both reading and writing.
        if out_tx.is_stalled() {
            break;
        }
        let next = tokio::select! {
            _ = out_tx.wait_stalled() => break,
            line = read_request_line(&mut input) => line,
        };
        let line = match next {
            Ok(Some(line)) => line,
            Ok(None) => break,
            Err(error) => {
                input_error = Some(error);
                break;
            }
        };
        while let Some(result) = requests.try_join_next() {
            report_request_completion(result, &out_tx).await;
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
            Ok(req) => req,
            Err(error) => {
                send_event(
                    &out_tx,
                    &Event::Error {
                        id: 0,
                        message: format!("invalid request: {error}"),
                    },
                )
                .await;
                continue;
            }
        };

        let (id, located) = request_id_and_path(&req);
        let target = match located {
            Some(Located { path, exec, cwd }) => {
                if let Err(message) =
                    validate_request_path(path).and_then(|()| validate_request_target(exec, cwd))
                {
                    send_event(&out_tx, &Event::Error { id, message }).await;
                    continue;
                }
                GitTarget::from_request(path, cwd.map(str::to_string), exec.to_vec())
            }
            None => GitTarget::local(PathBuf::from(".")),
        };
        let remote = target.is_remote();
        let index_lane = if remote { &remote_index_tx } else { &index_tx };

        match req {
            Request::Version { id } => {
                send_event(
                    &out_tx,
                    &Event::Version {
                        id,
                        version: env!("CARGO_PKG_VERSION"),
                        protocol: PROTOCOL_VERSION,
                        capabilities: protocol_capabilities(),
                    },
                )
                .await;
            }
            Request::Blame { id, path, .. } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_blame(id, path, target, tx, permit)
                    })
                    .await;
            }
            Request::BlameLine { id, path, lnum, .. } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_blame_line(id, path, target, lnum, tx, permit)
                    })
                    .await;
            }
            Request::Log {
                id, path, limit, ..
            } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_log(id, path, target, limit, tx, permit)
                    })
                    .await;
            }
            Request::GraphLog {
                id,
                path,
                limit,
                skip,
                ..
            } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_graph_log(id, path, target, limit, skip, tx, permit)
                    })
                    .await;
            }
            Request::RefCompare {
                id, path, commit, ..
            } => {
                let tx = out_tx.clone();
                pools
                    .spawn(
                        &mut requests,
                        id,
                        remote,
                        tx.clone(),
                        move |permit| async move {
                            let result = ref_compare(id, &target, &path, commit.as_deref()).await;
                            send_event(
                                &tx,
                                &result.unwrap_or_else(|message| Event::Error { id, message }),
                            )
                            .await;
                            drop(permit);
                        },
                    )
                    .await;
            }
            Request::Show { id, rev, file, .. } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_show(id, target, rev, file, tx, permit)
                    })
                    .await;
            }
            Request::Cat { id, path, rev, .. } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_cat(id, path, target, rev, tx, permit)
                    })
                    .await;
            }
            Request::Status {
                id,
                path,
                grep_buffers,
                ..
            } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_status(id, path, grep_buffers, target, tx, permit)
                    })
                    .await;
            }
            Request::Branch { id, path, .. } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_branch(id, path, target, tx, permit)
                    })
                    .await;
            }
            Request::Watch {
                id, interval_ms, ..
            } => {
                let tx = out_tx.clone();
                let watched = watched_repositories.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_watch(id, target, interval_ms, watched, tx, permit)
                    })
                    .await;
            }
            Request::Hunks {
                id, path, content, ..
            } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_hunks(id, path, target, content, tx, permit)
                    })
                    .await;
            }
            Request::Stage {
                id,
                path,
                lnum,
                last_lnum,
                ..
            } => {
                let last_lnum = last_lnum.unwrap_or(lnum).max(lnum);
                if index_lane
                    .send(IndexMutation::HunkStage {
                        id,
                        path,
                        target,
                        lnum,
                        last_lnum,
                    })
                    .await
                    .is_err()
                {
                    send_event(
                        &out_tx,
                        &Event::Error {
                            id,
                            message: "index mutation queue unavailable".to_string(),
                        },
                    )
                    .await;
                }
            }
            Request::Undo {
                id,
                path,
                lnum,
                last_lnum,
                ..
            } => {
                let last_lnum = last_lnum.unwrap_or(lnum).max(lnum);
                if index_lane
                    .send(IndexMutation::HunkUndo {
                        id,
                        path,
                        target,
                        lnum,
                        last_lnum,
                    })
                    .await
                    .is_err()
                {
                    send_event(
                        &out_tx,
                        &Event::Error {
                            id,
                            message: "index mutation queue unavailable".to_string(),
                        },
                    )
                    .await;
                }
            }
            Request::FileOp {
                id, path, op, file, ..
            } => {
                if let Err(message) = validate_request_path(&file) {
                    send_event(&out_tx, &Event::Error { id, message }).await;
                    continue;
                }
                if index_lane
                    .send(IndexMutation::FileOp {
                        id,
                        path,
                        target,
                        op,
                        file,
                    })
                    .await
                    .is_err()
                {
                    send_event(
                        &out_tx,
                        &Event::Error {
                            id,
                            message: "index mutation queue unavailable".to_string(),
                        },
                    )
                    .await;
                }
            }
            Request::CommitMessage { id, path, .. } => {
                let tx = out_tx.clone();
                pools
                    .spawn(&mut requests, id, remote, tx.clone(), move |permit| {
                        handle_commit_message(id, path, target, tx, permit)
                    })
                    .await;
            }
            Request::Commit {
                id,
                path,
                message,
                amend,
                ..
            } => {
                if index_lane
                    .send(IndexMutation::Commit {
                        id,
                        path,
                        target,
                        message,
                        amend,
                    })
                    .await
                    .is_err()
                {
                    send_event(
                        &out_tx,
                        &Event::Error {
                            id,
                            message: "index mutation queue unavailable".to_string(),
                        },
                    )
                    .await;
                }
            }
        }
    }

    drop(index_tx);
    drop(remote_index_tx);
    report_request_completion(index_worker.await, &out_tx).await;
    report_request_completion(remote_index_worker.await, &out_tx).await;
    while let Some(result) = requests.join_next().await {
        report_request_completion(result, &out_tx).await;
    }
    drop(out_tx);
    let _ = writer.await;
    match input_error {
        Some(error) => Err(error),
        None => Ok(()),
    }
}

const USAGE: &str = "\
Usage: simplegit-daemon [OPTION]

With no arguments the daemon serves newline-delimited JSON requests on stdin
and writes replies to stdout. That is how the Vim plugin starts it.

Options:
  -V, --version    print the version and exit
  -h, --help       print this help and exit
      --self-test  run one request through the daemon in-process and exit
      --preview-selected-lines FIRST LAST -- FILE
                   print a read-only saved-file preview (Linux x86-64)
      --stage-selected-lines-confirmed INDEX SAVED PROPOSED FIRST LAST -- FILE
                   stage only the explicitly confirmed preview (Linux x86-64)
";

/// Drives a real request through [`run`] over in-memory pipes.
///
/// The installer needs to know that the binary it just built actually works,
/// and a version string only proves the file is not corrupt.  This exercises
/// the parse → dispatch → reply path that every request takes.
async fn self_test() -> Result<(), String> {
    use tokio::io::AsyncReadExt;

    let request = format!("{}\n", serde_json::json!({"id": 1, "type": "version"}));

    // `run` spawns its writer task, so the sink has to be owned and 'static —
    // a borrowed Vec will not do.  A duplex pipe gives an owned write half;
    // run drops it on the way out, which is what ends the read below.
    let (mut client, server) = tokio::io::duplex(64 * 1024);
    run(request.as_bytes(), server)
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

    match parsed.get("protocol").and_then(serde_json::Value::as_u64) {
        Some(version) if version == u64::from(PROTOCOL_VERSION) => Ok(()),
        Some(version) => Err(format!(
            "daemon announced protocol {version}, this build is {PROTOCOL_VERSION}"
        )),
        None => Err(format!("reply carried no protocol version: {first}")),
    }
}

#[tokio::main]
async fn main() -> std::process::ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        None => {
            let result = run(io::stdin(), io::stdout()).await;
            match result {
                Ok(()) => std::process::ExitCode::SUCCESS,
                Err(error) => {
                    eprintln!("simplegit-daemon: {error}");
                    std::process::ExitCode::FAILURE
                }
            }
        }
        Some("--version" | "-V") => {
            println!("simplegit-daemon {}", env!("CARGO_PKG_VERSION"));
            std::process::ExitCode::SUCCESS
        }
        Some("--help" | "-h") => {
            println!("simplegit-daemon {}\n\n{USAGE}", env!("CARGO_PKG_VERSION"));
            std::process::ExitCode::SUCCESS
        }
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        Some(flag @ ("--preview-selected-lines" | "--preview-selected-buffer-lines")) => {
            match selected_line_preview::run_cli(
                &args[1..],
                flag == "--preview-selected-buffer-lines",
                std::io::stdin().lock(),
                std::io::stdout().lock(),
            ) {
                Ok(()) => std::process::ExitCode::SUCCESS,
                Err(message) => {
                    eprintln!("simplegit-daemon: {message}");
                    std::process::ExitCode::FAILURE
                }
            }
        }
        #[cfg(all(target_os = "linux", target_arch = "x86_64"))]
        Some("--stage-selected-lines-confirmed") => {
            match selected_line_preview::run_confirmed_stage(&args[1..], std::io::stdout().lock()) {
                Ok(()) => std::process::ExitCode::SUCCESS,
                Err(message) => {
                    eprintln!("simplegit-daemon: {message}");
                    std::process::ExitCode::FAILURE
                }
            }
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

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------

#[cfg(test)]
mod tests {
    use super::*;

    const UNCOMMITTED_SHA: &str = "0000000000000000000000000000000000000000";

    #[test]
    fn every_git_invocation_disables_colour_before_the_subcommand() {
        // Only the ordering is worth asserting on the argv: the settings have
        // to precede the subcommand, or git parses them as its arguments.
        // Whether the settings are the *right* ones is decided by
        // `no_reply_carries_ansi_escapes` below, against real git output.
        let command = git_command(&GitTarget::local(PathBuf::from(".")), &["log", "--graph"]);
        let args: Vec<String> = command
            .as_std()
            .get_args()
            .map(|arg| arg.to_string_lossy().into_owned())
            .collect();
        let (colour, subcommand) = args.split_at(GIT_COLOUR_ARGS.len());
        assert_eq!(colour, GIT_COLOUR_ARGS, "colour is disabled first");
        assert_eq!(subcommand, ["log", "--graph"], "then the subcommand");
    }

    fn command_argv(command: &tokio::process::Command) -> (String, Vec<String>) {
        let std = command.as_std();
        (
            std.get_program().to_string_lossy().into_owned(),
            std.get_args()
                .map(|arg| arg.to_string_lossy().into_owned())
                .collect(),
        )
    }

    /// With an exec prefix the argv is `<prefix> git -C <dir> <colour> <sub>`,
    /// run wherever the daemon runs: no current_dir, because the directory
    /// exists on the other machine, and no GIT_* environment, because it
    /// would only reach the local ssh client.
    #[test]
    fn an_exec_prefix_wraps_git_and_names_the_directory_remotely() {
        let target = GitTarget {
            exec: vec![
                "/opt/simpleremote-daemon".to_string(),
                "exec".to_string(),
                "--kind".to_string(),
                "ssh".to_string(),
                "--target".to_string(),
                "devbox".to_string(),
                "--root".to_string(),
                "/srv/app".to_string(),
                "--".to_string(),
            ],
            dir: PathBuf::from("/srv/app/src"),
        };
        let command = git_command(&target, &["status", "--porcelain=v2"]);
        let (program, args) = command_argv(&command);
        assert_eq!(program, "/opt/simpleremote-daemon");
        let mut expected: Vec<String> = target.exec[1..].to_vec();
        expected.extend(["git", "-C", "/srv/app/src"].map(str::to_string));
        expected.extend(GIT_COLOUR_ARGS.map(str::to_string));
        expected.extend(["status", "--porcelain=v2"].map(str::to_string));
        assert_eq!(args, expected);
        assert!(
            command.as_std().get_current_dir().is_none(),
            "a remote directory is never used as the local working directory"
        );
        let env: Vec<_> = command.as_std().get_envs().collect();
        assert!(
            env.is_empty(),
            "the local environment is left alone for a prefixed command: {env:?}"
        );

        // And the local form still pins its directory and scrubs the
        // repository environment, so the two cannot be confused.
        let local = git_command(&GitTarget::local(PathBuf::from("/tmp")), &["status"]);
        assert_eq!(local.as_std().get_program(), "git");
        assert_eq!(local.as_std().get_current_dir(), Some(Path::new("/tmp")));
        assert!(
            local
                .as_std()
                .get_envs()
                .any(|(key, value)| key == "GIT_OPTIONAL_LOCKS" && value.is_some())
        );
    }

    /// `exec` and `cwd` are additive: absent, a request means what it always
    /// meant; present, `cwd` replaces the local is-it-a-directory guess.
    #[test]
    fn requests_deserialize_with_and_without_a_target() {
        let plain: Request = serde_json::from_str(r#"{"type":"blame","id":1,"path":"/x/y.txt"}"#)
            .expect("a request without exec/cwd still parses");
        let (id, located) = request_id_and_path(&plain);
        let located = located.expect("blame names a path");
        assert_eq!(id, 1);
        assert_eq!(located.path, "/x/y.txt");
        assert!(located.exec.is_empty());
        assert_eq!(located.cwd, None);
        let target = GitTarget::from_request(located.path, None, Vec::new());
        assert!(!target.is_remote());
        assert_eq!(
            target.dir,
            PathBuf::from("/x"),
            "the parent of a non-directory"
        );

        let prefixed: Request = serde_json::from_str(
            r#"{"type":"hunks","id":2,"path":"/srv/app/a.rs","exec":["ssh","host"],"cwd":"/srv/app"}"#,
        )
        .expect("a request with exec/cwd parses");
        let (id, located) = request_id_and_path(&prefixed);
        let located = located.expect("hunks names a path");
        assert_eq!(id, 2);
        assert_eq!(located.exec, ["ssh", "host"]);
        assert_eq!(located.cwd, Some("/srv/app"));
        let target = GitTarget::from_request(
            located.path,
            located.cwd.map(str::to_string),
            located.exec.to_vec(),
        );
        assert!(target.is_remote());
        assert_eq!(
            target.dir,
            PathBuf::from("/srv/app"),
            "cwd wins over the guess"
        );
        assert_eq!(
            target.with_dir(PathBuf::from("/srv")).exec,
            target.exec,
            "with_dir keeps the prefix"
        );

        // A directory request (status, commit) carries an explicit cwd on the
        // remote side because the daemon cannot stat it; locally the guess is
        // still what an old client relies on.
        let status: Request = serde_json::from_str(
            r#"{"type":"status","id":3,"path":"/","exec":["docker","exec","-i","c"],"cwd":"/work"}"#,
        )
        .unwrap();
        let (_, located) = request_id_and_path(&status);
        assert_eq!(located.unwrap().cwd, Some("/work"));

        // Version carries no path and therefore no target.
        let version: Request = serde_json::from_str(r#"{"type":"version","id":0}"#).unwrap();
        assert!(request_id_and_path(&version).1.is_none());
    }

    #[test]
    fn exec_prefixes_are_bounded() {
        assert!(validate_request_target(&[], None).is_ok());
        assert!(validate_request_target(&["ssh".to_string()], Some("/x")).is_ok());
        let too_many: Vec<String> = (0..=MAX_EXEC_PREFIX_ELEMENTS)
            .map(|index| format!("arg{index}"))
            .collect();
        assert!(validate_request_target(&too_many, None).is_err());
        assert!(validate_request_target(&[String::new()], None).is_err());
        assert!(validate_request_target(&["a\0b".to_string()], None).is_err());
        assert!(validate_request_target(&["x".repeat(MAX_REQUEST_PATH_BYTES + 1)], None).is_err());
        assert!(validate_request_target(&[], Some("")).is_err());
        assert!(validate_request_target(&[], Some("/a\0b")).is_err());
        // A prefix without a working directory is refused: the guess the
        // local filesystem would make is meaningless for a remote path.
        assert!(validate_request_target(&["ssh".to_string()], None).is_err());
    }

    /// The CR of a CRLF terminator is framing, not payload, so it must not
    /// count against a limit documented in payload bytes.  This copy of the
    /// reader used to admit only `MAX_REQUEST_LINE_BYTES` into the buffer and
    /// to check the length before popping the CR, which made the effective
    /// limit one byte smaller for every CRLF client than for every LF one --
    /// and one byte smaller than the number its own error message prints.
    #[tokio::test]
    async fn crlf_at_the_exact_line_limit_is_accepted() {
        let mut input = vec![b'x'; MAX_REQUEST_LINE_BYTES];
        input.extend_from_slice(b"\r\n");
        let mut reader = BufReader::new(input.as_slice());
        let line = read_request_line(&mut reader)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        assert_eq!(line.len(), MAX_REQUEST_LINE_BYTES);
    }

    #[tokio::test]
    async fn one_payload_byte_over_the_line_limit_is_refused() {
        for terminator in [&b"\n"[..], &b"\r\n"[..]] {
            let mut input = vec![b'x'; MAX_REQUEST_LINE_BYTES + 1];
            input.extend_from_slice(terminator);
            let mut reader = BufReader::new(input.as_slice());
            let error = read_request_line(&mut reader)
                .await
                .unwrap()
                .unwrap()
                .unwrap_err();
            assert_eq!(
                error,
                format!("request line exceeds {MAX_REQUEST_LINE_BYTES} bytes")
            );
        }
    }

    /// The line limit and the per-field limits have to agree about what a legal
    /// request is.  `hunks` is the widest one: it carries a path, buffer
    /// content, an exec prefix and a cwd at once, and every one of them may be
    /// control bytes that JSON escapes sixfold.  Before the exec and cwd fields
    /// entered the derivation, a request every field validator accepts was
    /// refused by the reader that runs before them, with an id of 0.
    #[tokio::test]
    async fn accepts_the_widest_request_after_json_escaping() {
        let escaped = "\u{1}";
        let path = escaped.repeat(MAX_REQUEST_PATH_BYTES);
        let content = escaped.repeat(MAX_CONTENT_BYTES);
        let exec: Vec<String> = (0..MAX_EXEC_PREFIX_ELEMENTS)
            .map(|_| escaped.repeat(MAX_REQUEST_PATH_BYTES))
            .collect();
        let request = format!(
            "{}\n",
            serde_json::json!({
                "type": "hunks",
                "id": 42,
                "path": path,
                "content": content,
                "exec": exec,
                "cwd": path,
            })
        );
        assert!(request.len() <= MAX_REQUEST_LINE_BYTES + 1);

        let mut reader = BufReader::new(request.as_bytes());
        let line = read_request_line(&mut reader)
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        match serde_json::from_str::<Request>(&line).unwrap() {
            Request::Hunks {
                id,
                path,
                content,
                exec,
                cwd,
            } => {
                assert_eq!(id, 42);
                assert_eq!(path.len(), MAX_REQUEST_PATH_BYTES);
                assert_eq!(content.unwrap().len(), MAX_CONTENT_BYTES);
                assert_eq!(exec.len(), MAX_EXEC_PREFIX_ELEMENTS);
                assert!(validate_request_path(&path).is_ok());
                assert!(validate_request_target(&exec, cwd.as_deref()).is_ok());
            }
            other => panic!("expected a hunks request, got {other:?}"),
        }
    }

    /// A client that stops reading must not park the daemon.  The send used to
    /// be awaited with no deadline, so a full stdout queue held the sending
    /// task -- and eventually the read loop -- until the client came back,
    /// which is how a daemon outlives the Vim that started it.
    #[tokio::test]
    async fn stdout_backpressure_fails_the_session_closed() {
        let (sender, mut rx) = tokio::sync::mpsc::channel(1);
        let out = EventTx::new(sender);
        // The read loop parks here while a request task does the sending.
        let waiter = tokio::spawn({
            let out = out.clone();
            async move { out.wait_stalled().await }
        });

        send_event(
            &out,
            &Event::Error {
                id: 1,
                message: "queued".to_string(),
            },
        )
        .await;
        assert!(!out.is_stalled());

        let started = std::time::Instant::now();
        tokio::time::timeout(
            EVENT_SEND_TIMEOUT * 2,
            send_event(
                &out,
                &Event::Error {
                    id: 2,
                    message: "blocked".to_string(),
                },
            ),
        )
        .await
        .expect("the send observes its own deadline");
        assert!(started.elapsed() >= EVENT_SEND_TIMEOUT);
        assert!(out.is_stalled());
        assert!(out.is_closed());

        tokio::time::timeout(EVENT_SEND_TIMEOUT, waiter)
            .await
            .expect("a parked wait_stalled is woken")
            .unwrap();

        // Fail closed: nothing is queued behind the stall, and the events that
        // did fit are still the ones the client would read.
        send_event(
            &out,
            &Event::Error {
                id: 3,
                message: "after the stall".to_string(),
            },
        )
        .await;
        drop(out);
        let queued: Vec<String> = std::iter::from_fn(|| rx.try_recv().ok()).collect();
        assert_eq!(queued.len(), 1);
        assert!(queued[0].contains("\"id\":1"));
    }

    #[tokio::test]
    async fn wait_stalled_returns_at_once_when_the_session_already_stalled() {
        let (sender, _rx) = tokio::sync::mpsc::channel(1);
        let out = EventTx::new(sender);
        out.mark_stalled();
        tokio::time::timeout(EVENT_SEND_TIMEOUT, out.wait_stalled())
            .await
            .expect("an already-stalled session does not wait for a notification");
    }

    /// The whole request path with a prefix, against real git: `env` is a
    /// prefix that runs whatever follows it locally, so `env git -C dir ...`
    /// exercises the prefixed argv shape end to end.  Reads, the live diff
    /// (index through the prefix, `diff --no-index` local), an index mutation
    /// through the remote lane and the refused watch are all covered.
    #[tokio::test]
    async fn prefixed_requests_run_git_through_the_prefix() {
        use std::process::Command;
        use tokio::io::AsyncReadExt;

        if Command::new("git").arg("--version").output().is_err()
            || Command::new("env").arg("true").output().is_err()
        {
            return;
        }
        let repo = temp_fixture_dir("prefixed-repo");
        let git = |args: &[&str]| {
            let output = Command::new("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .output()
                .unwrap();
            assert!(
                output.status.success(),
                "git {args:?}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
        };
        git(&["init", "-q"]);
        git(&["config", "user.email", "test@example.com"]);
        git(&["config", "user.name", "Test"]);
        git(&["config", "commit.gpgsign", "false"]);
        std::fs::create_dir_all(repo.join("sub")).unwrap();
        std::fs::write(
            repo.join("sub/sample.txt"),
            "before
keep
",
        )
        .unwrap();
        git(&["add", "sub/sample.txt"]);
        git(&["commit", "-q", "-m", "initial"]);
        std::fs::write(
            repo.join("sub/sample.txt"),
            "after
keep
",
        )
        .unwrap();

        // The path the "remote" side sees is the same path here; what matters
        // is that the daemon never consults its own filesystem for `cwd` and
        // runs git through the prefix rather than directly.
        let file = repo.join("sub/sample.txt");
        let dir = repo.join("sub");
        let exec = ["env"];
        let requests = [
            serde_json::json!({"type": "blame", "id": 1, "path": file, "exec": exec, "cwd": dir}),
            serde_json::json!({"type": "blame_line", "id": 2, "path": file, "lnum": 2, "exec": exec, "cwd": dir}),
            serde_json::json!({"type": "status", "id": 3, "path": dir, "exec": exec, "cwd": dir}),
            serde_json::json!({"type": "branch", "id": 4, "path": dir, "exec": exec, "cwd": dir}),
            serde_json::json!({"type": "hunks", "id": 5, "path": file, "exec": exec, "cwd": dir}),
            serde_json::json!({"type": "hunks", "id": 6, "path": file, "content": "before
keep
live
", "exec": exec, "cwd": dir}),
            serde_json::json!({"type": "cat", "id": 7, "path": file, "rev": "HEAD", "exec": exec, "cwd": dir}),
            serde_json::json!({"type": "watch", "id": 8, "path": dir, "exec": exec, "cwd": dir}),
            serde_json::json!({"type": "log", "id": 10, "path": file, "exec": exec, "cwd": dir}),
        ];
        // The reads run concurrently with each other; the stage that would
        // change what they see goes through a second daemon run below.
        let stage = [
            serde_json::json!({"type": "stage", "id": 9, "path": file, "lnum": 1, "exec": exec, "cwd": dir}),
        ];
        let mut replies: HashMap<u64, serde_json::Value> = HashMap::new();
        for batch in [&requests[..], &stage[..]] {
            let input = batch
                .iter()
                .map(|request| format!("{request}\n"))
                .collect::<String>();
            let (mut client, server) = tokio::io::duplex(256 * 1024);
            run(input.as_bytes(), server).await.unwrap();
            let mut response = String::new();
            client.read_to_string(&mut response).await.unwrap();
            for line in response.lines() {
                let reply: serde_json::Value = serde_json::from_str(line).unwrap();
                if let Some(id) = reply["id"].as_u64() {
                    replies.insert(id, reply);
                }
            }
        }
        for id in 1..=10u64 {
            assert!(replies.contains_key(&id), "request {id} was answered");
        }
        assert_eq!(replies[&1]["type"], "blame", "{}", replies[&1]);
        assert_eq!(replies[&1]["lines"].as_array().unwrap().len(), 2);
        assert_eq!(replies[&2]["type"], "blame_line", "{}", replies[&2]);
        assert_eq!(replies[&2]["summary"], "initial");
        assert_eq!(replies[&3]["type"], "status", "{}", replies[&3]);
        assert_eq!(
            replies[&3]["root"],
            serde_json::Value::String(
                std::fs::canonicalize(&repo)
                    .unwrap()
                    .to_string_lossy()
                    .into_owned()
            ),
            "status reports the repository root"
        );
        assert_eq!(replies[&4]["type"], "branch", "{}", replies[&4]);
        assert!(!replies[&4]["head"].as_str().unwrap().is_empty());
        assert_eq!(replies[&5]["type"], "hunks", "{}", replies[&5]);
        assert_eq!(replies[&5]["hunks"].as_array().unwrap().len(), 1);
        assert_eq!(replies[&6]["type"], "hunks", "{}", replies[&6]);
        assert_eq!(
            replies[&6]["hunks"][0]["lines"][1], "+live",
            "the live diff reads the index through the prefix and diffs locally"
        );
        assert_eq!(replies[&7]["type"], "cat", "{}", replies[&7]);
        assert_eq!(replies[&7]["lines"][0], "before");
        assert_eq!(replies[&8]["type"], "error", "{}", replies[&8]);
        assert!(
            replies[&8]["message"]
                .as_str()
                .unwrap()
                .contains("unavailable for remote workspaces"),
            "{}",
            replies[&8]
        );
        assert_eq!(replies[&9]["type"], "hunk_op", "{}", replies[&9]);
        assert_eq!(replies[&10]["type"], "log", "{}", replies[&10]);
        // The stage went through the remote index lane and really applied.
        let staged = Command::new("git")
            .arg("-C")
            .arg(&repo)
            .args(["diff", "--cached", "--name-only"])
            .output()
            .unwrap();
        assert_eq!(
            String::from_utf8_lossy(&staged.stdout).trim(),
            "sub/sample.txt"
        );

        std::fs::remove_dir_all(&repo).unwrap();
    }

    /// The version handshake advertises the prefix support, which is what the
    /// client gates on: an older daemon would ignore `exec` and run local git
    /// on a path that only exists somewhere else.
    #[test]
    fn remote_exec_is_advertised() {
        assert_eq!(protocol_capabilities().get(CAP_REMOTE_EXEC), Some(&true));
    }

    /// Every reply the daemon sends is either parsed or rendered verbatim into
    /// a scratch buffer, so a single ANSI escape breaks it. This asserts that
    /// on the output rather than on the argv, because the argv version passed
    /// while `:SimpleGitShow` was still returning escapes: `-c color.ui=false`
    /// looks like it covers everything, but git resolves `color.<slot>` first
    /// and only falls back to `color.ui`, so a user with `color.diff = always`
    /// kept getting a coloured `show`.
    #[tokio::test]
    async fn no_reply_carries_ansi_escapes() {
        use std::process::Command;
        use tokio::io::AsyncReadExt;

        if Command::new("git").arg("--version").output().is_err() {
            return;
        }
        let repo = temp_fixture_dir("colour-repo");
        let git = |args: &[&str]| {
            let output = Command::new("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .output()
                .unwrap();
            assert!(
                output.status.success(),
                "git {args:?}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
        };
        git(&["init", "-q"]);
        git(&["config", "user.email", "test@example.com"]);
        git(&["config", "user.name", "Test"]);
        git(&["config", "commit.gpgsign", "false"]);
        // Every per-command slot a user can turn on, not just color.ui: the
        // bug was that the specific keys win over the general one.
        for slot in ["ui", "branch", "diff", "grep", "showBranch", "status"] {
            git(&["config", &format!("color.{slot}"), "always"]);
        }
        for slot in [
            "advice",
            "interactive",
            "pager",
            "push",
            "remote",
            "transport",
        ] {
            git(&["config", &format!("color.{slot}"), "true"]);
        }
        std::fs::write(repo.join("sample.txt"), "before\nkeep\n").unwrap();
        git(&["add", "sample.txt"]);
        git(&["commit", "-q", "-m", "initial"]);
        std::fs::write(repo.join("sample.txt"), "after\nkeep\n").unwrap();
        git(&["add", "sample.txt"]);
        git(&["commit", "-q", "-m", "second"]);
        std::fs::write(repo.join("sample.txt"), "third\nkeep\n").unwrap();

        let file = repo.join("sample.txt");
        let requests = [
            serde_json::json!({"type": "show", "id": 1, "path": file, "rev": "HEAD"}),
            serde_json::json!({"type": "log", "id": 2, "path": file, "limit": 10}),
            serde_json::json!({"type": "graph_log", "id": 3, "path": file, "limit": 10}),
            serde_json::json!({"type": "blame", "id": 4, "path": file}),
            serde_json::json!({"type": "blame_line", "id": 5, "path": file, "lnum": 1}),
            serde_json::json!({"type": "status", "id": 6, "path": file}),
            serde_json::json!({"type": "branch", "id": 7, "path": file}),
            serde_json::json!({"type": "hunks", "id": 8, "path": file}),
            serde_json::json!({"type": "cat", "id": 9, "path": file, "rev": "HEAD"}),
        ];
        let input = requests
            .iter()
            .map(|request| format!("{request}\n"))
            .collect::<String>();
        let (mut client, server) = tokio::io::duplex(256 * 1024);
        run(input.as_bytes(), server).await.unwrap();
        let mut response = String::new();
        client.read_to_string(&mut response).await.unwrap();

        let mut answered = Vec::new();
        for line in response.lines() {
            let reply: serde_json::Value = serde_json::from_str(line).unwrap();
            assert!(
                !line.contains("\\u001b") && !line.contains('\u{1b}'),
                "reply carries ANSI escapes: {line}"
            );
            assert_ne!(
                reply["type"], "error",
                "request failed instead of answering: {line}"
            );
            if let Some(id) = reply["id"].as_u64() {
                answered.push(id);
            }
        }
        answered.sort_unstable();
        assert_eq!(
            answered,
            (1..=requests.len() as u64).collect::<Vec<_>>(),
            "every request must have been answered, or nothing was inspected"
        );

        std::fs::remove_dir_all(&repo).unwrap();
    }

    struct ErrorAfterInput {
        bytes: Vec<u8>,
        position: usize,
        errored: bool,
    }

    impl AsyncRead for ErrorAfterInput {
        fn poll_read(
            mut self: std::pin::Pin<&mut Self>,
            _cx: &mut std::task::Context<'_>,
            buf: &mut tokio::io::ReadBuf<'_>,
        ) -> std::task::Poll<io::Result<()>> {
            if self.position < self.bytes.len() {
                let start = self.position;
                let count = buf.remaining().min(self.bytes.len() - start);
                buf.put_slice(&self.bytes[start..start + count]);
                self.position += count;
                return std::task::Poll::Ready(Ok(()));
            }
            if !self.errored {
                self.errored = true;
                return std::task::Poll::Ready(Err(io::Error::other("injected input failure")));
            }
            std::task::Poll::Ready(Ok(()))
        }
    }

    #[test]
    fn blame_line_porcelain_is_parsed() {
        let sha_a = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        let sha_b = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
        let stdout = format!(
            "{sha_a} 1 1 2\n\
             author Alice\n\
             author-mail <alice@example.com>\n\
             author-time 1700000000\n\
             author-tz +0000\n\
             summary first commit\n\
             filename foo.txt\n\
             \tline one\n\
             {sha_a} 2 2\n\
             author Alice\n\
             author-time 1700000000\n\
             summary first commit\n\
             filename foo.txt\n\
             \tline two\n\
             {sha_b} 1 3 1\n\
             author Bob\n\
             author-time 1710000000\n\
             summary second commit\n\
             filename foo.txt\n\
             \tline three\n"
        );
        let result = parse_blame(&stdout);
        assert_eq!(result.lines, vec![sha_a, sha_a, sha_b]);
        assert_eq!(result.commits.len(), 2);
        assert_eq!(result.commits[sha_a].author, "Alice");
        assert_eq!(result.commits[sha_a].email, "alice@example.com");
        assert_eq!(result.commits[sha_a].time, 1_700_000_000);
        assert_eq!(result.commits[sha_b].summary, "second commit");
    }

    /// Plain `--porcelain` -- what both blame paths now request -- emits the
    /// header block only for the first line of a commit; every later line of
    /// the same commit is a bare sha line followed by its content.  Nothing
    /// pinned that before, and it is precisely what makes the switch away from
    /// --line-porcelain safe.
    /// The live diff writes the unsaved buffer to disk to hand it to
    /// `git diff --no-index`.  That file must be unreadable by anyone else and
    /// must never be an attacker's symlink to somewhere interesting.
    #[cfg(unix)]
    #[tokio::test]
    async fn live_diff_scratch_files_are_private() {
        use std::os::unix::fs::PermissionsExt;

        let base = temp_fixture_dir("scratch-private");
        let dir = create_scratch_dir(&base).expect("scratch directory");
        let mode = std::fs::metadata(&dir)
            .expect("scratch directory exists")
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o700, "scratch directory is private");

        let file = dir.join("private-probe");
        write_private(&file, "unsaved buffer contents")
            .await
            .expect("write");
        let mode = std::fs::metadata(&file)
            .expect("scratch file exists")
            .permissions()
            .mode()
            & 0o777;
        assert_eq!(mode, 0o600, "scratch file is owner-only");
        assert_eq!(
            std::fs::read_to_string(&file).unwrap(),
            "unsaved buffer contents"
        );
        std::fs::remove_file(&file).unwrap();

        // A path that already exists -- here a symlink, the interesting case --
        // is refused rather than followed and truncated.
        let target = dir.join("target");
        std::fs::write(&target, "do not clobber me").unwrap();
        let link = dir.join("symlink-probe");
        std::os::unix::fs::symlink(&target, &link).unwrap();
        assert!(
            write_private(&link, "attacker payload").await.is_err(),
            "an existing path must not be written through"
        );
        assert_eq!(
            std::fs::read_to_string(&target).unwrap(),
            "do not clobber me"
        );
        std::fs::remove_file(&link).unwrap();
        std::fs::remove_file(&target).unwrap();
        std::fs::remove_dir_all(&base).unwrap();
    }

    /// A live diff must leave nothing behind.  Cleanup used to sit on the
    /// normal return path of `main`, which a daemon never reaches: simplecore
    /// stops it with SIGTERM and escalates to SIGKILL, so every daemon that had
    /// ever served a live diff leaked one empty 0700 directory -- one per Vim
    /// session, per `:SimpleGitRestart` and per crash-restart.  The lifetime
    /// now belongs to the request, which is the only moment the process is
    /// certainly still alive.
    #[tokio::test]
    async fn live_diff_leaves_no_scratch_directory_behind() {
        use std::process::Command;

        if Command::new("git").arg("--version").output().is_err() {
            return;
        }
        let repo = temp_fixture_dir("scratch-reap-repo");
        let git = |args: &[&str]| {
            let output = Command::new("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .output()
                .unwrap();
            assert!(
                output.status.success(),
                "git {args:?}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
        };
        git(&["init", "-q"]);
        git(&["config", "user.email", "test@example.com"]);
        git(&["config", "user.name", "Test"]);
        std::fs::write(repo.join("sample.txt"), "before\n").unwrap();
        git(&["add", "sample.txt"]);

        let base = temp_fixture_dir("scratch-reap-base");
        let file = repo.join("sample.txt");
        let diff = buffer_hunk_diff_in(
            &base,
            7,
            &file.to_string_lossy(),
            &GitTarget::local(repo.clone()),
            "after\n",
        )
        .await
        .expect("live diff against the index");
        assert!(
            diff.contains("+after"),
            "the live diff still reports the unsaved change: {diff}"
        );
        let leftovers: Vec<String> = std::fs::read_dir(&base)
            .unwrap()
            .map(|entry| entry.unwrap().file_name().to_string_lossy().into_owned())
            .collect();
        assert!(
            leftovers.is_empty(),
            "the live diff left {leftovers:?} behind"
        );

        std::fs::remove_dir_all(&base).unwrap();
        std::fs::remove_dir_all(&repo).unwrap();
    }

    /// A private directory under the system temp directory, named so that a
    /// failed run is traceable to the test that made it.
    fn temp_fixture_dir(label: &str) -> PathBuf {
        use std::time::{SystemTime, UNIX_EPOCH};

        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir =
            std::env::temp_dir().join(format!("simplegit-{label}-{}-{nonce}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn blame_porcelain_repeats_only_the_sha() {
        let sha_a = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
        let sha_b = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";
        let stdout = format!(
            "{sha_a} 1 1 2\n\
             author Alice\n\
             author-mail <alice@example.com>\n\
             author-time 1700000000\n\
             summary first commit\n\
             filename foo.txt\n\
             \tline one\n\
             {sha_a} 2 2\n\
             \tline two\n\
             {sha_b} 3 3 1\n\
             author Bob\n\
             author-mail <bob@example.com>\n\
             author-time 1710000000\n\
             summary second commit\n\
             filename foo.txt\n\
             \tline three\n\
             {sha_a} 4 4\n\
             \tline four\n"
        );
        let result = parse_blame(&stdout);
        assert_eq!(result.lines, vec![sha_a, sha_a, sha_b, sha_a]);
        // The abbreviated repeats must reuse the first block, not blank it out.
        assert_eq!(result.commits.len(), 2);
        assert_eq!(result.commits[sha_a].author, "Alice");
        assert_eq!(result.commits[sha_a].email, "alice@example.com");
        assert_eq!(result.commits[sha_a].summary, "first commit");
        assert_eq!(result.commits[sha_a].time, 1_700_000_000);
        assert_eq!(result.commits[sha_b].author, "Bob");
    }

    /// `git blame --porcelain -L n,n` returns a single block; the daemon
    /// reports it as one commit rather than a whole-file map.
    #[test]
    fn blame_of_one_line_yields_one_commit() {
        let sha = "cccccccccccccccccccccccccccccccccccccccc";
        let stdout = format!(
            "{sha} 42 42 1\n\
             author Carol\n\
             author-mail <carol@example.com>\n\
             author-time 1720000000\n\
             summary only this line\n\
             filename foo.txt\n\
             \tthe line itself\n"
        );
        let result = parse_blame(&stdout);
        assert_eq!(result.lines, vec![sha]);
        assert_eq!(result.commits[sha].author, "Carol");
        assert_eq!(result.commits[sha].email, "carol@example.com");
        assert_eq!(result.commits[sha].summary, "only this line");
    }

    #[test]
    fn blame_uncommitted_lines_use_zero_sha() {
        let stdout = format!(
            "{UNCOMMITTED_SHA} 1 1 1\n\
             author Not Committed Yet\n\
             author-time 1700000000\n\
             summary Version of foo.txt from foo.txt\n\
             filename foo.txt\n\
             \tdirty line\n"
        );
        let result = parse_blame(&stdout);
        assert_eq!(result.lines, vec![UNCOMMITTED_SHA]);
    }

    #[test]
    fn log_entries_are_parsed_and_garbage_skipped() {
        let sha = "cccccccccccccccccccccccccccccccccccccccc";
        let stdout = format!("{sha}\u{1f}Carol\u{1f}1720000000\u{1f}fix: subject\nnot-a-line\n");
        let entries = parse_log(&stdout);
        assert_eq!(
            entries,
            vec![LogEntry {
                sha: sha.to_string(),
                author: "Carol".to_string(),
                time: 1_720_000_000,
                subject: "fix: subject".to_string(),
            }]
        );
    }

    #[test]
    fn status_v2_records_are_parsed() {
        let stdout = b"# branch.oid deadbeef\0\
# branch.head main\0\
1 .M N... 100644 100644 100644 aaaa bbbb src/line\nbreak.rs\0\
2 R. N... 100644 100644 100644 aaaa bbbb R100 new\t\xe5\x90\x8d\xe5\xad\x97.txt\0\
old:123:\"name.txt\0\
u UU N... 100644 100644 100644 100644 aaaa bbbb cccc conflict.rs\0\
? untracked\n\xe5\x90\x8d\xe5\xad\x97.txt\0";
        let result = parse_status(stdout);
        assert_eq!(result.branch, "main");
        assert_eq!(result.entries.len(), 4);
        // No `# branch.ab` header: no upstream, not "unknown".
        assert_eq!((result.ahead, result.behind), (0, 0));
        assert_eq!(result.entries[0].xy, ".M");
        assert_eq!(result.entries[0].path, "src/line\nbreak.rs");
        assert_eq!(result.entries[1].path, "new\t\u{540d}\u{5b57}.txt");
        assert_eq!(
            result.entries[1].orig.as_deref(),
            Some("old:123:\"name.txt")
        );
        assert_eq!(result.entries[2].xy, "uUU");
        assert_eq!(result.entries[2].path, "conflict.rs");
        assert_eq!(result.entries[3].xy, "??");
        assert_eq!(result.entries[3].path, "untracked\n\u{540d}\u{5b57}.txt");
    }

    #[test]
    fn status_reports_upstream_distance() {
        let stdout = b"# branch.oid deadbeef\0\
# branch.head feature\0\
# branch.upstream origin/feature\0\
# branch.ab +12 -3\0\
1 .M N... 100644 100644 100644 aaaa bbbb src/lib.rs\0";
        let result = parse_status(stdout);
        assert_eq!(result.branch, "feature");
        assert_eq!((result.ahead, result.behind), (12, 3));
        assert_eq!(result.entries.len(), 1);

        // A malformed count must not poison the rest of the header.
        let broken = b"# branch.head main\0# branch.ab +x -2\0";
        let result = parse_status(broken);
        assert_eq!((result.ahead, result.behind), (0, 2));
    }

    #[tokio::test]
    async fn status_round_trips_rename_and_special_paths_through_json() {
        use std::process::Command;
        use tokio::io::AsyncReadExt;

        if Command::new("git").arg("--version").output().is_err() {
            return;
        }
        let repo = temp_fixture_dir("status-special-paths");
        let git = |args: &[&str]| {
            let output = Command::new("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .output()
                .unwrap();
            assert!(
                output.status.success(),
                "git {args:?}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
        };
        git(&["init", "-q"]);
        git(&["config", "user.email", "test@example.com"]);
        git(&["config", "user.name", "Test"]);
        git(&["config", "commit.gpgsign", "false"]);

        let old = "old:123:\t\u{540d}\u{5b57}.txt";
        let renamed = "new\n\"\u{540d}\u{5b57}\".txt";
        let untracked = "untracked\tline\n\u{540d}\u{5b57}.txt";
        std::fs::write(repo.join(old), "old\n").unwrap();
        git(&["add", "--", old]);
        git(&["commit", "-q", "-m", "initial"]);
        git(&["mv", "--", old, renamed]);
        std::fs::write(repo.join(untracked), "new\n").unwrap();

        let request = format!(
            "{}\n",
            serde_json::json!({"type": "status", "id": 71, "path": repo})
        );
        let (mut client, server) = tokio::io::duplex(64 * 1024);
        run(request.as_bytes(), server).await.unwrap();
        let mut response = String::new();
        client.read_to_string(&mut response).await.unwrap();
        let reply: serde_json::Value = serde_json::from_str(response.trim()).unwrap();
        assert_eq!(reply["type"], "status", "{reply}");
        let entries = reply["entries"].as_array().unwrap();
        let rename = entries
            .iter()
            .find(|entry| entry["orig"] == old)
            .expect("rename entry retains its original special path");
        assert_eq!(rename["path"], renamed);
        assert!(
            entries.iter().any(|entry| entry["path"] == untracked),
            "untracked special path survives status JSON: {reply}"
        );

        // The path returned by status is the exact path accepted by the index
        // mutation path; no dequoting or display-only representation is needed.
        let request = format!(
            "{}\n",
            serde_json::json!({
                "type": "file_op", "id": 72, "path": repo,
                "op": "add", "file": untracked
            })
        );
        let (mut client, server) = tokio::io::duplex(64 * 1024);
        run(request.as_bytes(), server).await.unwrap();
        response.clear();
        client.read_to_string(&mut response).await.unwrap();
        let reply: serde_json::Value = serde_json::from_str(response.trim()).unwrap();
        assert_eq!(reply["type"], "file_op", "{reply}");
        let staged = Command::new("git")
            .arg("-C")
            .arg(&repo)
            .args(["diff", "--cached", "--name-only", "-z"])
            .output()
            .unwrap();
        assert!(
            staged
                .stdout
                .split(|byte| *byte == 0)
                .any(|path| path == untracked.as_bytes()),
            "the exact status path was staged"
        );

        std::fs::remove_dir_all(repo).unwrap();
    }

    fn pathspec_git(repo: &Path, args: &[&str]) -> Vec<u8> {
        let output = std::process::Command::new("git")
            .arg("-C")
            .arg(repo)
            .args(args)
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&output.stderr)
        );
        output.stdout
    }

    fn pathspec_repo() -> PathBuf {
        let repo = temp_fixture_dir("literal-pathspec");
        pathspec_git(&repo, &["init", "-q"]);
        pathspec_git(&repo, &["config", "user.email", "test@example.com"]);
        pathspec_git(&repo, &["config", "user.name", "Test"]);
        pathspec_git(&repo, &["config", "commit.gpgsign", "false"]);
        repo
    }

    async fn pathspec_request(
        mut request: serde_json::Value,
        cwd: &Path,
        remote: bool,
    ) -> serde_json::Value {
        use tokio::io::AsyncReadExt;
        request["id"] = serde_json::json!(1);
        request["cwd"] = serde_json::json!(cwd);
        if remote {
            // Exercise the remote argv without an SSH server or network.
            request["exec"] = serde_json::json!(["env"]);
        }
        let input = format!("{request}\n");
        let (mut client, server) = tokio::io::duplex(256 * 1024);
        run(input.as_bytes(), server).await.unwrap();
        let mut response = String::new();
        client.read_to_string(&mut response).await.unwrap();
        let reply: serde_json::Value = serde_json::from_str(response.trim()).unwrap();
        assert_ne!(reply["type"], "error", "{request}: {reply}");
        reply
    }

    #[tokio::test]
    async fn ref_compare_resolves_annotated_tags_and_pins_literal_paths() {
        let repo = pathspec_repo();
        let sub = repo.join("sub");
        std::fs::create_dir(&sub).unwrap();
        let name = ":(glob)*";
        std::fs::write(sub.join(name), "中文\r\nsecond").unwrap();
        std::fs::write(sub.join("other"), "other\n").unwrap();
        std::fs::write(sub.join("binary"), [0, 1]).unwrap();
        std::fs::write(sub.join("long"), vec![b'A'; 20000]).unwrap();
        pathspec_git(&repo, &["add", "--all"]);
        pathspec_git(&repo, &["commit", "-qm", "first"]);
        pathspec_git(&repo, &["tag", "-a", "release", "-m", "annotated"]);
        pathspec_git(&repo, &["branch", "old"]);
        let file = sub.join(name);
        let request = serde_json::json!({"type":"ref_compare", "path":file});
        let reply = pathspec_request(request.clone(), &sub, false).await;
        assert_eq!(reply["type"], "ref_list");
        let refs = reply["refs"].as_array().unwrap();
        let oid = refs
            .iter()
            .find(|r| r["name"] == "refs/tags/release")
            .unwrap()["sha"]
            .as_str()
            .unwrap();
        assert!(
            refs.iter()
                .any(|r| r["name"] == "refs/heads/old" && r["sha"] == oid)
        );
        std::fs::write(&file, "later").unwrap();
        pathspec_git(&repo, &["commit", "-qam", "later"]);
        pathspec_git(&repo, &["branch", "-f", "old"]);
        let mut request = request;
        request["commit"] = serde_json::json!(oid);
        let snapshot = pathspec_request(request, &sub, false).await;
        assert_eq!(snapshot["lines"], serde_json::json!(["中文", "second"]));
        assert_eq!(snapshot["eol"], false);
        let target = GitTarget::local(sub);
        for bad in ["missing", "binary", "long"] {
            assert!(ref_compare(1, &target, bad, Some(oid)).await.is_err());
        }
        assert!(ref_compare(1, &target, name, Some("HEAD")).await.is_err());
        std::fs::remove_dir_all(repo).unwrap();
    }

    #[tokio::test]
    async fn changed_search_expands_untracked_dirs_and_checks_buffer_paths_literally() {
        let repo = pathspec_repo();
        let sub = repo.join("sub");
        std::fs::create_dir(&sub).unwrap();
        let live = ":(glob)*";
        for name in [live, "clean", "sub/other", "sub/changed"] {
            std::fs::write(repo.join(name), "before\n").unwrap();
        }
        std::fs::write(repo.join(".gitignore"), "ignored\n").unwrap();
        pathspec_git(&repo, &["add", "--all"]);
        pathspec_git(&repo, &["commit", "-qm", "initial"]);
        std::fs::create_dir(repo.join("new")).unwrap();
        for name in ["ignored", "new/中 文", "sub/changed"] {
            std::fs::write(repo.join(name), "after\n").unwrap();
        }
        let request = serde_json::json!({"type":"status", "path":sub,
            "grep_buffers":[live, "sub/changed", "ignored"]});
        let reply = pathspec_request(request, &sub, false).await;
        let mut paths: Vec<_> = reply["entries"]
            .as_array()
            .unwrap()
            .iter()
            .map(|entry| entry["path"].as_str().unwrap())
            .collect();
        paths.sort_unstable();
        assert_eq!(paths, [live, "new/中 文", "sub/changed"]);
        assert!(
            add_modified_buffers(
                &GitTarget::local(repo.clone()),
                &["../outside".into()],
                &mut StatusResult::default(),
            )
            .await
            .is_err()
        );
        std::fs::remove_dir_all(repo).unwrap();
    }

    #[tokio::test]
    async fn literal_file_operations_only_change_selected_path_local_and_prefixed() {
        let names = [
            "*",
            "[ab]",
            ":(exclude)other",
            ":(glob)*",
            "-leading",
            "space name",
            "line\nbreak",
            "中文",
        ];
        for remote in [false, true] {
            let repo = pathspec_repo();
            let sub = repo.join("sub");
            std::fs::create_dir(&sub).unwrap();
            std::fs::write(repo.join("outside"), "before\n").unwrap();
            for name in names.into_iter().chain(["other", "a"]) {
                std::fs::write(sub.join(name), "before\n").unwrap();
            }
            pathspec_git(&repo, &["add", "--all"]);
            pathspec_git(&repo, &["commit", "-qm", "initial"]);
            std::fs::write(repo.join("outside"), "after\n").unwrap();
            for name in names.into_iter().chain(["other", "a"]) {
                std::fs::write(sub.join(name), "after\n").unwrap();
            }
            for name in names {
                let request =
                    serde_json::json!({"type":"file_op", "path":sub, "op":"add", "file":name});
                pathspec_request(request, &sub, remote).await;
                assert_eq!(
                    pathspec_git(&repo, &["diff", "--cached", "--name-only", "-z"]),
                    format!("sub/{name}\0").as_bytes()
                );
                pathspec_git(&repo, &["add", "--all"]);
                pathspec_request(
                    serde_json::json!({"type":"file_op", "path":sub, "op":"reset", "file":name}),
                    &sub,
                    remote,
                )
                .await;
                assert_eq!(
                    pathspec_git(&repo, &["diff", "--name-only", "-z"]),
                    format!("sub/{name}\0").as_bytes()
                );
                pathspec_git(&repo, &["reset", "-q"]);
            }
            // Repository-wide operations deliberately keep their top pathspec,
            // even when invoked from a nested directory.
            pathspec_request(
                serde_json::json!({"type":"file_op", "path":sub, "op":"add_all", "file":"."}),
                &sub,
                remote,
            )
            .await;
            assert!(pathspec_git(&repo, &["diff", "--name-only", "-z"]).is_empty());
            pathspec_request(
                serde_json::json!({"type":"file_op", "path":sub, "op":"reset_all", "file":"."}),
                &sub,
                remote,
            )
            .await;
            assert!(pathspec_git(&repo, &["diff", "--cached", "--name-only", "-z"]).is_empty());
            // A removed literal filename must stage its removal only.
            std::fs::remove_file(sub.join("*")).unwrap();
            pathspec_request(
                serde_json::json!({"type":"file_op", "path":sub, "op":"add", "file":"*"}),
                &sub,
                remote,
            )
            .await;
            assert_eq!(
                pathspec_git(&repo, &["diff", "--cached", "--name-only", "-z"]),
                b"sub/*\0"
            );
            std::fs::remove_dir_all(repo).unwrap();
        }
    }

    #[tokio::test]
    async fn crlf_hunks_stage_and_undo_without_changing_other_line_endings() {
        for remote in [false, true] {
            // Also cover mixed endings and a final bare CR without a newline.
            for mixed in [false, true] {
                let repo = pathspec_repo();
                pathspec_git(&repo, &["config", "core.autocrlf", "false"]);
                pathspec_git(&repo, &["config", "core.safecrlf", "false"]);
                let middle = if mixed {
                    "three\nfour\r\n"
                } else {
                    "three\r\nfour\r\n"
                };
                let tail = if mixed { "six\r" } else { "six\r\n" };
                let changed_tail = if mixed {
                    "six changed\r"
                } else {
                    "six changed\r\n"
                };
                let before = format!("one\r\ntwo\r\n{middle}five\r\n{tail}");
                let changed =
                    format!("one\r\ntwo changed\r\n{middle}five changed\r\n{changed_tail}");
                let staged = format!("one\r\ntwo changed\r\n{middle}five\r\n{tail}");
                let sub = repo.join("sub");
                std::fs::create_dir(&sub).unwrap();
                let file = sub.join("sample.txt");
                std::fs::write(&file, &before).unwrap();
                pathspec_git(&repo, &["add", "--all"]);
                std::fs::write(&file, &changed).unwrap();

                pathspec_request(
                    serde_json::json!({"type":"stage", "path":file, "lnum":2}),
                    &sub,
                    remote,
                )
                .await;
                assert_eq!(
                    pathspec_git(&repo, &["show", ":sub/sample.txt"]),
                    staged.as_bytes()
                );
                assert_eq!(std::fs::read(&file).unwrap(), changed.as_bytes());

                pathspec_request(
                    serde_json::json!({"type":"undo", "path":file, "lnum":5, "last_lnum":6}),
                    &sub,
                    remote,
                )
                .await;
                assert_eq!(std::fs::read(&file).unwrap(), staged.as_bytes());
                assert_eq!(
                    pathspec_git(&repo, &["show", ":sub/sample.txt"]),
                    staged.as_bytes()
                );
                pathspec_git(&repo, &["diff", "--quiet"]);
                std::fs::remove_dir_all(repo).unwrap();
            }
        }
    }

    #[tokio::test]
    async fn literal_file_reads_and_hunk_mutations_do_not_include_other_paths() {
        for remote in [false, true] {
            for name in ["*", "[ab]", ":(exclude)other", ":(glob)*"] {
                let repo = pathspec_repo();
                let sub = repo.join("sub");
                std::fs::create_dir(&sub).unwrap();
                let file = sub.join(name);
                std::fs::write(&file, "selected-before\nkeep\n").unwrap();
                std::fs::write(sub.join("other"), "decoy-before\nkeep\n").unwrap();
                std::fs::write(sub.join("a"), "second-decoy\nkeep\n").unwrap();
                pathspec_git(&repo, &["add", "--all"]);
                pathspec_git(&repo, &["commit", "-qm", "initial"]);
                std::fs::write(sub.join("other"), "decoy-committed\nkeep\n").unwrap();
                pathspec_git(&repo, &["add", "--all"]);
                pathspec_git(&repo, &["commit", "-qm", "decoy-only"]);
                let log =
                    pathspec_request(serde_json::json!({"type":"log", "path":file}), &sub, remote)
                        .await;
                assert_eq!(log["entries"].as_array().unwrap().len(), 1, "{log}");
                let show = pathspec_request(
                    serde_json::json!({"type":"show", "path":file, "file":file, "rev":"HEAD~1"}),
                    &sub,
                    remote,
                )
                .await;
                let lines = show["lines"].as_array().unwrap();
                assert!(lines.iter().any(|line| line == "+selected-before"));
                assert!(
                    !lines
                        .iter()
                        .any(|line| line.as_str().unwrap().contains("decoy")),
                    "{show}"
                );
                std::fs::write(&file, "selected-after\nkeep\n").unwrap();
                std::fs::write(sub.join("other"), "decoy-after\nkeep\n").unwrap();
                std::fs::write(sub.join("a"), "second-decoy-after\nkeep\n").unwrap();
                let hunks = pathspec_request(
                    serde_json::json!({"type":"hunks", "path":file}),
                    &sub,
                    remote,
                )
                .await;
                assert_eq!(hunks["hunks"].as_array().unwrap().len(), 1, "{hunks}");
                assert_eq!(hunks["hunks"][0]["lines"][2], "+selected-after");
                // Object/index syntax isn't a pathspec and must not be escaped.
                let cat = pathspec_request(
                    serde_json::json!({"type":"cat", "path":file, "rev":"HEAD"}),
                    &sub,
                    remote,
                )
                .await;
                assert_eq!(cat["lines"][0], "selected-before");
                let live = pathspec_request(serde_json::json!({"type":"hunks", "path":file, "content":"selected-live\nkeep\n"}), &sub, remote).await;
                assert_eq!(live["hunks"][0]["lines"][2], "+selected-live");
                pathspec_request(
                    serde_json::json!({"type":"stage", "path":file, "lnum":1}),
                    &sub,
                    remote,
                )
                .await;
                assert_eq!(
                    pathspec_git(&repo, &["diff", "--cached", "--name-only", "-z"]),
                    format!("sub/{name}\0").as_bytes()
                );
                pathspec_git(&repo, &["reset", "-q"]);
                pathspec_request(
                    serde_json::json!({"type":"undo", "path":file, "lnum":1}),
                    &sub,
                    remote,
                )
                .await;
                assert_eq!(
                    std::fs::read_to_string(&file).unwrap(),
                    "selected-before\nkeep\n"
                );
                assert_eq!(
                    std::fs::read_to_string(sub.join("other")).unwrap(),
                    "decoy-after\nkeep\n"
                );
                std::fs::remove_dir_all(repo).unwrap();
            }
        }
    }

    #[test]
    fn file_operations_distinguish_one_file_from_the_repository() {
        assert_eq!(
            file_op_args("add", "dir/file.txt").unwrap(),
            vec!["--literal-pathspecs", "add", "--", "dir/file.txt"]
        );
        assert_eq!(
            file_op_args("reset", "dir/file.txt").unwrap(),
            vec!["--literal-pathspecs", "reset", "-q", "--", "dir/file.txt"]
        );
        assert_eq!(
            file_op_args("add_all", ".").unwrap(),
            vec!["add", "--all", "--", ":/"]
        );
        assert_eq!(
            file_op_args("reset_all", ".").unwrap(),
            vec!["reset", "-q", "--", ":/"]
        );
        assert!(file_op_args("remove", "file.txt").is_err());
    }

    #[test]
    fn suspicious_revisions_are_rejected() {
        assert!(validate_rev("HEAD").is_ok());
        assert!(validate_rev("main~3").is_ok());
        assert!(validate_rev("--upload-pack=evil").is_err());
        assert!(validate_rev("a\nb").is_err());
        assert!(validate_rev("").is_err());
    }

    #[tokio::test]
    async fn version_handshake_round_trips() {
        let input = b"{\"type\":\"version\",\"id\":0}\n".to_vec();
        let (client, server) = tokio::io::duplex(64 * 1024);
        let (mut client_read, mut client_write) = tokio::io::split(client);
        let (server_read, server_write) = tokio::io::split(server);
        let daemon = tokio::spawn(run(server_read, server_write));
        client_write.write_all(&input).await.unwrap();
        // Dropping a split write half does not close the duplex stream; an
        // explicit shutdown is what delivers EOF to the daemon.
        client_write.shutdown().await.unwrap();
        drop(client_write);
        let mut response = String::new();
        tokio::io::AsyncReadExt::read_to_string(&mut client_read, &mut response)
            .await
            .unwrap();
        daemon.await.unwrap().unwrap();
        assert!(response.contains("\"type\":\"version\""));
        assert!(response.contains("\"protocol\":5"));
        let version: serde_json::Value =
            serde_json::from_str(response.lines().next().unwrap()).expect("version reply is JSON");
        assert_eq!(
            version["capabilities"][CAP_REPOSITORY_FILE_OPS],
            serde_json::Value::Bool(true)
        );
        assert_eq!(
            version["capabilities"][CAP_BRANCH_SUMMARY],
            serde_json::Value::Bool(true)
        );
        assert_eq!(
            version["capabilities"][CAP_BLAME_LINE],
            serde_json::Value::Bool(true)
        );
        assert_eq!(
            version["capabilities"][CAP_HUNK_RANGE],
            serde_json::Value::Bool(true)
        );
    }

    #[test]
    fn upstream_distance_reads_left_as_behind() {
        // git prints the left side -- the upstream -- first.
        assert_eq!(parse_left_right("3\t7\n"), (7, 3));
        assert_eq!(parse_left_right("0\t0\n"), (0, 0));
        // Without an upstream git fails and the parser is never reached, but a
        // truncated or malformed line must still not panic.
        assert_eq!(parse_left_right(""), (0, 0));
        assert_eq!(parse_left_right("x\ty"), (0, 0));
    }

    #[tokio::test]
    async fn input_errors_drain_queued_index_operations_before_returning() {
        use tokio::io::AsyncReadExt;

        let request = serde_json::json!({
            "type": "file_op", "id": 77, "path": ".",
            "op": "unsupported", "file": "sample.txt"
        })
        .to_string()
            + "\n";
        let input = ErrorAfterInput {
            bytes: request.into_bytes(),
            position: 0,
            errored: false,
        };
        let (mut client, server) = tokio::io::duplex(64 * 1024);
        let error = run(input, server).await.unwrap_err();
        assert_eq!(error.kind(), io::ErrorKind::Other);

        let mut response = String::new();
        client.read_to_string(&mut response).await.unwrap();
        let reply: serde_json::Value = serde_json::from_str(response.trim()).unwrap();
        assert_eq!(reply["id"], 77);
        assert!(
            reply["message"]
                .as_str()
                .unwrap()
                .contains("unsupported file operation")
        );
    }

    #[tokio::test]
    async fn index_mutations_execute_in_fifo_order() {
        let (queue_tx, queue_rx) = tokio::sync::mpsc::channel(4);
        let (event_sender, _event_rx) = tokio::sync::mpsc::channel(4);
        let event_tx = EventTx::new(event_sender);
        let observed = Arc::new(std::sync::Mutex::new(Vec::new()));

        queue_tx
            .send(IndexMutation::Probe {
                id: 1,
                delay_ms: 40,
                observed: observed.clone(),
            })
            .await
            .unwrap();
        queue_tx
            .send(IndexMutation::Probe {
                id: 2,
                delay_ms: 0,
                observed: observed.clone(),
            })
            .await
            .unwrap();
        drop(queue_tx);

        run_index_mutations(
            queue_rx,
            event_tx,
            Arc::new(Semaphore::new(MAX_CONCURRENT_GIT_REQUESTS)),
        )
        .await;
        assert_eq!(*observed.lock().unwrap(), vec![1, 2]);
    }

    #[tokio::test]
    async fn burst_file_mutations_preserve_request_order() {
        use std::process::Command;
        use std::time::{SystemTime, UNIX_EPOCH};
        use tokio::io::AsyncReadExt;

        if Command::new("git").arg("--version").output().is_err() {
            return;
        }
        let nonce = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let repo = std::env::temp_dir().join(format!(
            "simplegit-index-fifo-{}-{nonce}",
            std::process::id()
        ));
        std::fs::create_dir_all(&repo).unwrap();
        let git = |args: &[&str]| {
            let output = Command::new("git")
                .arg("-C")
                .arg(&repo)
                .args(args)
                .output()
                .unwrap();
            assert!(
                output.status.success(),
                "git {args:?}: {}",
                String::from_utf8_lossy(&output.stderr)
            );
        };
        git(&["init", "-q"]);
        git(&["config", "user.email", "test@example.com"]);
        git(&["config", "user.name", "Test"]);
        git(&["config", "commit.gpgsign", "false"]);
        std::fs::write(repo.join("sample.txt"), "before\n").unwrap();
        git(&["add", "sample.txt"]);
        git(&["commit", "-q", "-m", "initial"]);
        std::fs::write(repo.join("sample.txt"), "after\n").unwrap();

        // Do not wait for add before sending reset.  Concurrent handlers used
        // to race on index.lock and could leave either final state; the FIFO
        // lane must answer in input order and leave the second operation last.
        let input = format!(
            "{}\n{}\n",
            serde_json::json!({
                "type": "file_op", "id": 41, "path": repo,
                "op": "add", "file": "sample.txt"
            }),
            serde_json::json!({
                "type": "file_op", "id": 42, "path": repo,
                "op": "reset", "file": "sample.txt"
            })
        );
        let (mut client, server) = tokio::io::duplex(64 * 1024);
        run(input.as_bytes(), server).await.unwrap();
        let mut response = String::new();
        client.read_to_string(&mut response).await.unwrap();
        let replies = response
            .lines()
            .map(|line| serde_json::from_str::<serde_json::Value>(line).unwrap())
            .collect::<Vec<_>>();
        assert_eq!(
            replies
                .iter()
                .map(|reply| reply["id"].as_u64().unwrap())
                .collect::<Vec<_>>(),
            vec![41, 42]
        );
        git(&["diff", "--cached", "--quiet"]);
        std::fs::remove_dir_all(repo).unwrap();
    }

    const DIFF_FIXTURE: &str = "\
diff --git a/src/lib.rs b/src/lib.rs\n\
index aaaa111..bbbb222 100644\n\
--- a/src/lib.rs\n\
+++ b/src/lib.rs\n\
@@ -3 +3 @@ fn top()\n\
-old line\n\
+new line\n\
@@ -10,0 +11,2 @@ fn mid()\n\
+added one\n\
+added two\n\
@@ -20,3 +22,0 @@ fn tail()\n\
-gone one\n\
-gone two\n\
-gone three\n";

    #[test]
    fn hunk_headers_are_parsed() {
        assert_eq!(parse_hunk_header("@@ -3 +3 @@ fn x()"), Some((3, 1, 3, 1)));
        assert_eq!(parse_hunk_header("@@ -10,0 +11,2 @@"), Some((10, 0, 11, 2)));
        assert_eq!(parse_hunk_header("@@ -20,3 +22,0 @@"), Some((20, 3, 22, 0)));
        assert_eq!(parse_hunk_header("@@ garbage"), None);
        assert_eq!(parse_hunk_header("not a header"), None);
    }

    #[test]
    fn diff_hunks_are_parsed() {
        let hunks = parse_hunks(DIFF_FIXTURE);
        assert_eq!(hunks.len(), 3);
        assert_eq!((hunks[0].old_start, hunks[0].old_count), (3, 1));
        assert_eq!((hunks[0].new_start, hunks[0].new_count), (3, 1));
        assert_eq!(hunks[0].lines.len(), 3);
        assert_eq!(
            hunks[1].lines,
            vec!["@@ -10,0 +11,2 @@ fn mid()", "+added one", "+added two"]
        );
        assert_eq!((hunks[2].new_start, hunks[2].new_count), (22, 0));
    }

    #[test]
    fn hunk_coverage_handles_deletions() {
        assert!(hunk_covers(3, 1, 3));
        assert!(!hunk_covers(3, 1, 4));
        assert!(hunk_covers(11, 2, 12));
        assert!(!hunk_covers(11, 2, 13));
        // Pure deletion anchors on new_start, clamped to line 1.
        assert!(hunk_covers(22, 0, 22));
        assert!(!hunk_covers(22, 0, 21));
        assert!(hunk_covers(0, 0, 1));
    }

    #[test]
    fn hunk_patch_is_extracted_with_file_header() {
        let patch = extract_hunk_patch(DIFF_FIXTURE, 11, false).unwrap();
        assert!(patch.starts_with("diff --git a/src/lib.rs b/src/lib.rs\n"));
        assert!(patch.contains("+++ b/src/lib.rs\n"));
        assert!(patch.contains("@@ -10,0 +11,2 @@"));
        assert!(patch.contains("+added one\n+added two\n"));
        assert!(!patch.contains("old line"));
        assert!(!patch.contains("gone one"));
        assert!(extract_hunk_patch(DIFF_FIXTURE, 5, false).is_none());
        assert!(extract_hunk_patch("", 1, false).is_none());
    }

    #[test]
    fn lone_hunk_headers_rebase_on_the_target_side() {
        // Forward (stage): the old range is absolute for the index.
        assert_eq!(lone_hunk_header(3, 1, 5, 1, false, 0), "@@ -3,1 +3,1 @@");
        assert_eq!(
            lone_hunk_header(10, 0, 11, 2, false, 0),
            "@@ -10,0 +11,2 @@"
        );
        assert_eq!(
            lone_hunk_header(20, 3, 22, 0, false, 0),
            "@@ -20,3 +19,0 @@"
        );
        assert_eq!(lone_hunk_header(0, 0, 1, 2, false, 0), "@@ -0,0 +1,2 @@");
        // Reverse (undo): the new range is absolute for the working tree.
        assert_eq!(lone_hunk_header(3, 1, 5, 1, true, 0), "@@ -5,1 +5,1 @@");
        assert_eq!(lone_hunk_header(10, 0, 11, 2, true, 0), "@@ -10,0 +11,2 @@");
        assert_eq!(lone_hunk_header(20, 3, 22, 0, true, 0), "@@ -23,3 +22,0 @@");
        // The staged '+seven' regression: insertion extracted after a net -1
        // earlier hunk must land after old line 6, not before it.
        assert_eq!(lone_hunk_header(6, 0, 6, 1, false, 0), "@@ -6,0 +7,1 @@");
        // With earlier hunks of the same patch kept, the rebased side slides by
        // their net growth: two lines added above move this one down by two.
        assert_eq!(
            lone_hunk_header(20, 1, 22, 1, false, 2),
            "@@ -20,1 +22,1 @@"
        );
        assert_eq!(
            lone_hunk_header(20, 3, 22, 0, false, -1),
            "@@ -20,3 +18,0 @@"
        );
        assert_eq!(
            lone_hunk_header(20, 1, 22, 1, true, -2),
            "@@ -20,1 +22,1 @@"
        );
        // A delta can never push a start below zero.
        assert_eq!(lone_hunk_header(1, 1, 1, 1, false, -9), "@@ -1,1 +0,1 @@");
    }

    #[test]
    fn a_range_keeps_every_overlapping_hunk_in_one_patch() {
        // Lines 3..12 overlap the first two hunks and not the deletion at 22.
        let patch = extract_hunk_patches(DIFF_FIXTURE, 3, 12, false).unwrap();
        assert!(patch.starts_with("diff --git a/src/lib.rs b/src/lib.rs\n"));
        assert!(patch.contains("-old line\n+new line\n"));
        assert!(patch.contains("+added one\n+added two\n"));
        assert!(!patch.contains("gone one"));
        // The first hunk is line-neutral, so the second is not displaced.
        assert!(patch.contains("@@ -3,1 +3,1 @@"));
        assert!(patch.contains("@@ -10,0 +11,2 @@"));

        // The whole file: the deletion now follows a +2 insertion, so on the
        // index side it lands two lines further down than it would alone.
        let patch = extract_hunk_patches(DIFF_FIXTURE, 1, 100, false).unwrap();
        assert!(patch.contains("@@ -20,3 +21,0 @@"));
        assert_eq!(patch.matches("@@ -").count(), 3);

        // Reverting the same range rebases the other side instead: the
        // deletion is restored after the +2 insertion has been taken away.
        let patch = extract_hunk_patches(DIFF_FIXTURE, 1, 100, true).unwrap();
        assert!(patch.contains("@@ -3,1 +3,1 @@"));
        assert!(patch.contains("@@ -10,0 +11,2 @@"));
        assert!(patch.contains("@@ -21,3 +22,0 @@"));

        // A range that touches no hunk yields no patch at all, so nothing is
        // applied -- rather than a header-only patch git would reject.
        assert!(extract_hunk_patches(DIFF_FIXTURE, 4, 9, false).is_none());
        // A pure deletion is reachable only through its anchor line.
        assert!(extract_hunk_patches(DIFF_FIXTURE, 22, 22, false).is_some());
        assert!(extract_hunk_patches(DIFF_FIXTURE, 23, 40, false).is_none());
    }

    #[test]
    fn parse_graph_log_splits_commit_and_connector_rows() {
        let sep = '\u{1f}';
        let stdout = format!(
            "* {sep}abc1234{sep}2026-07-26{sep}Alice{sep}HEAD -> main, origin/main{sep}Subject one\n\
             | * {sep}def5678{sep}2026-07-25{sep}Bob{sep}{sep}feature: two\n\
             |/\n\
             * {sep}0011223{sep}2026-07-24{sep}Carol{sep}tag: v1.0{sep}three\n"
        );
        let rows = parse_graph_log(&stdout);
        assert_eq!(rows.len(), 4);
        assert_eq!(rows[0].graph, "* ");
        assert_eq!(rows[0].sha, "abc1234");
        assert_eq!(rows[0].refs, "HEAD -> main, origin/main");
        assert_eq!(rows[0].subject, "Subject one");
        assert_eq!(rows[1].graph, "| * ");
        assert_eq!(rows[1].refs, "");
        // Connector-only line carries the graph text and nothing else.
        assert_eq!(rows[2].graph, "|/");
        assert_eq!(rows[2].sha, "");
        assert_eq!(rows[3].date, "2026-07-24");
        assert_eq!(rows[3].refs, "tag: v1.0");
    }

    #[test]
    fn parse_graph_log_ignores_malformed_field_counts() {
        // Fewer than five fields after the graph prefix must degrade to a
        // connector row instead of misaligning columns.
        let stdout = "* \u{1f}abc1234\u{1f}2026-07-26\n";
        let rows = parse_graph_log(stdout);
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].sha, "");
        assert_eq!(rows[0].graph, "* ");
    }
}
