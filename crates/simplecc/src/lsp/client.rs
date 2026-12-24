use anyhow::{Result, bail};
use globset::{GlobBuilder, GlobMatcher};
use lsp_types::*;
use serde_json::{Value, json};
use std::collections::HashMap;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicI64, AtomicU64, Ordering};
use std::time::{Duration, Instant};
use tokio::sync::{Mutex, RwLock, mpsc, oneshot};

use super::transport::LspTransport;
use super::types;

/// Default timeout for feature requests. Long enough for a server that is
/// still warming up, short enough that a stuck request cannot hold a daemon
/// task for minutes.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(30);
/// Timeout for cursor-driven requests that are superseded on movement.
const CURSOR_REQUEST_TIMEOUT: Duration = Duration::from_secs(15);
/// Commands may compile or run project code; give them the long timeout.
const EXECUTE_COMMAND_TIMEOUT: Duration = Duration::from_secs(120);
/// Semantic-token URIs kept in the delta cache before old entries are evicted.
const SEMTOK_CACHE_LIMIT: usize = 64;
const WATCHED_FILES_METHOD: &str = "workspace/didChangeWatchedFiles";

#[derive(Clone, Copy)]
enum ExecutionIdentity<'a> {
    CodeLens(u64, &'a str),
    CodeAction(u64, &'a str),
}

#[derive(Default)]
struct CompletionCache {
    generation: u64,
    items: Vec<lsp_types::CompletionItem>,
}

/// A lens index is meaningful only inside the exact document reply that
/// supplied it. Generation is the editor request sequence, so an older task
/// cannot replace the cache even if it starts or completes later.
#[derive(Default)]
struct CodeLensCache {
    generation: u64,
    uri: String,
    items: Vec<lsp_types::CodeLens>,
}

impl CodeLensCache {
    fn begin(&mut self, generation: u64, uri: &str) -> bool {
        if generation <= self.generation || uri.is_empty() {
            return false;
        }
        self.generation = generation;
        self.uri = uri.to_owned();
        self.items.clear();
        true
    }

    fn matches(&self, generation: u64, uri: &str) -> bool {
        generation > 0 && !uri.is_empty() && self.generation == generation && self.uri == uri
    }

    fn replace(&mut self, generation: u64, uri: &str, items: Vec<lsp_types::CodeLens>) -> bool {
        if !self.matches(generation, uri) {
            return false;
        }
        self.items = items;
        true
    }

    fn invalidate(&mut self) {
        // Keep the request watermark: an already-spawned old task must not
        // re-open this generation after a document or server refresh edge.
        self.uri.clear();
        self.items.clear();
    }

    fn invalidate_uri(&mut self, uri: &str) {
        if self.uri == uri {
            self.invalidate();
        }
    }

    fn lens(&self, generation: u64, uri: &str, index: usize) -> Result<lsp_types::CodeLens> {
        if !self.matches(generation, uri) {
            bail!("stale code lens identity; refresh code lenses for this document");
        }
        self.items
            .get(index)
            .cloned()
            .ok_or_else(|| anyhow::anyhow!("invalid code lens index; refresh code lenses"))
    }
}

#[derive(Default)]
struct CodeActionCache {
    generation: u64,
    uri: String,
    items: Vec<lsp_types::CodeActionOrCommand>,
}

impl CodeActionCache {
    fn begin(&mut self, generation: u64, uri: &str) -> bool {
        if generation <= self.generation || uri.is_empty() {
            return false;
        }
        self.generation = generation;
        self.uri = uri.to_owned();
        self.items.clear();
        true
    }

    fn matches(&self, generation: u64, uri: &str) -> bool {
        generation > 0 && !uri.is_empty() && self.generation == generation && self.uri == uri
    }

    fn replace(
        &mut self,
        generation: u64,
        uri: &str,
        items: Vec<lsp_types::CodeActionOrCommand>,
    ) -> bool {
        if !self.matches(generation, uri) {
            return false;
        }
        self.items = items;
        true
    }

    fn invalidate(&mut self) {
        // Keep the request watermark: an already-spawned old task must not
        // re-open this generation after a document or server refresh edge.
        self.uri.clear();
        self.items.clear();
    }

    fn invalidate_uri(&mut self, uri: &str) {
        if self.uri == uri {
            self.invalidate();
        }
    }

    fn action(
        &self,
        generation: u64,
        uri: &str,
        index: usize,
    ) -> Result<lsp_types::CodeActionOrCommand> {
        if !self.matches(generation, uri) {
            bail!("stale code action identity; refresh code actiones for this document");
        }
        self.items
            .get(index)
            .cloned()
            .ok_or_else(|| anyhow::anyhow!("invalid code action index; refresh code actiones"))
    }
}

#[derive(Clone)]
struct SemanticTokenCache {
    result_id: Option<String>,
    data: Vec<lsp_types::SemanticToken>,
    last_used: Instant,
}

#[derive(Clone)]
struct WatchedFilePattern {
    base_uri: url::Url,
    // Registration-time snapshot for local symlink/alias bases. No per-event
    // filesystem lookup: deleted files and removed base directories still match.
    canonical_base_uri: Option<url::Url>,
    matcher: GlobMatcher,
    kind: u8,
}

#[derive(Clone)]
struct RegisteredCapability {
    method: String,
    watched_files: Option<Vec<WatchedFilePattern>>,
}

#[derive(Default)]
struct DynamicRegistrations {
    by_id: HashMap<String, RegisteredCapability>,
}

impl WatchedFilePattern {
    fn matches(&self, uri: &str, change_type: u32) -> bool {
        let kind = match change_type {
            1 => WatchKind::Create.bits(),
            2 => WatchKind::Change.bits(),
            3 => WatchKind::Delete.bits(),
            _ => return false,
        };
        if self.kind & kind == 0 {
            return false;
        }
        let Ok(uri) = url::Url::parse(uri) else {
            return false;
        };
        relative_uri_path(&self.base_uri, &uri).is_some_and(|path| self.matcher.is_match(path))
            || self.canonical_base_uri.as_ref().is_some_and(|base| {
                relative_uri_path(base, &uri).is_some_and(|path| self.matcher.is_match(path))
            })
    }
}

impl DynamicRegistrations {
    fn register(&mut self, registrations: Vec<(String, RegisteredCapability)>) {
        for (id, registration) in registrations {
            self.by_id.insert(id, registration);
        }
    }

    fn unregister(&mut self, unregisterations: &[Unregistration]) {
        for unregister in unregisterations {
            if self
                .by_id
                .get(&unregister.id)
                .is_some_and(|registration| registration.method == unregister.method)
            {
                self.by_id.remove(&unregister.id);
            }
        }
    }

    fn matches_watched_file(&self, uri: &str, change_type: u32) -> bool {
        self.by_id.values().any(|registration| {
            registration.method == WATCHED_FILES_METHOD
                && registration.watched_files.as_ref().is_some_and(|watchers| {
                    watchers
                        .iter()
                        .any(|watcher| watcher.matches(uri, change_type))
                })
        })
    }
}

fn relative_uri_path(base: &url::Url, uri: &url::Url) -> Option<String> {
    if base.scheme() == "file" && uri.scheme() == "file" {
        let base = base.to_file_path().ok()?;
        let path = uri.to_file_path().ok()?;
        return path
            .strip_prefix(base)
            .ok()
            .map(|path| path.to_string_lossy().replace('\\', "/"));
    }
    if base.scheme() != uri.scheme()
        || base.host_str() != uri.host_str()
        || base.port_or_known_default() != uri.port_or_known_default()
    {
        return None;
    }
    let base_path = base.path().trim_end_matches('/');
    let path = uri.path().strip_prefix(base_path)?;
    if !path.is_empty() && !path.starts_with('/') {
        return None;
    }
    Some(path.trim_start_matches('/').to_string())
}

fn compile_watched_file_pattern(
    watcher: FileSystemWatcher,
    workspace_root_uri: &str,
) -> std::result::Result<WatchedFilePattern, String> {
    let (base_uri, pattern) = match watcher.glob_pattern {
        GlobPattern::String(pattern) => (workspace_root_uri.to_string(), pattern),
        GlobPattern::Relative(relative) => {
            let base_uri = match relative.base_uri {
                OneOf::Left(folder) => folder.uri.as_str().to_string(),
                OneOf::Right(uri) => uri.as_str().to_string(),
            };
            (base_uri, relative.pattern)
        }
    };
    let base_uri = url::Url::parse(&base_uri)
        .map_err(|error| format!("invalid watched-files base URI: {error}"))?;
    let mut builder = GlobBuilder::new(&pattern);
    builder.literal_separator(true).backslash_escape(false);
    let matcher = builder
        .build()
        .map_err(|error| format!("invalid watched-files glob {pattern:?}: {error}"))?
        .compile_matcher();
    Ok(WatchedFilePattern {
        base_uri,
        canonical_base_uri: None,
        matcher,
        kind: watcher.kind.map_or(7, |kind| kind.bits()),
    })
}

fn parse_registrations(
    params: Option<&Value>,
    workspace_root_uri: &str,
) -> std::result::Result<Vec<(String, RegisteredCapability)>, String> {
    let params: RegistrationParams = serde_json::from_value(params.cloned().unwrap_or(Value::Null))
        .map_err(|error| format!("invalid capability registration: {error}"))?;
    params
        .registrations
        .into_iter()
        .map(|registration| {
            let watched_files = if registration.method == WATCHED_FILES_METHOD {
                let options: DidChangeWatchedFilesRegistrationOptions = serde_json::from_value(
                    registration.register_options.clone().unwrap_or(Value::Null),
                )
                .map_err(|error| format!("invalid watched-files registration: {error}"))?;
                Some(
                    options
                        .watchers
                        .into_iter()
                        .map(|watcher| compile_watched_file_pattern(watcher, workspace_root_uri))
                        .collect::<std::result::Result<Vec<_>, _>>()?,
                )
            } else {
                None
            };
            Ok((
                registration.id,
                RegisteredCapability {
                    method: registration.method,
                    watched_files,
                },
            ))
        })
        .collect()
}

type ParsedRegistrations = Vec<(String, RegisteredCapability)>;

const WATCH_BASE_RESOLUTION_TIMEOUT: Duration = Duration::from_millis(500);
// A timed-out filesystem syscall cannot be canceled. Keep its permit until it
// actually returns, so unresponsive FUSE/NFS paths cannot pile up worker threads.
static WATCH_BASE_RESOLUTION_SLOTS: std::sync::LazyLock<Arc<tokio::sync::Semaphore>> =
    std::sync::LazyLock::new(|| Arc::new(tokio::sync::Semaphore::new(4)));

async fn try_resolve_registration_bases(
    registrations: ParsedRegistrations,
    slots: Arc<tokio::sync::Semaphore>,
    deadline: Duration,
    resolve: impl FnOnce(ParsedRegistrations) -> ParsedRegistrations + Send + 'static,
) -> ParsedRegistrations {
    let Ok(permit) = slots.try_acquire_owned() else {
        return registrations;
    };
    let candidate = registrations.clone();
    let job = tokio::task::spawn_blocking(move || {
        let _permit = permit;
        resolve(candidate)
    });
    match tokio::time::timeout(deadline, job).await {
        Ok(Ok(resolved)) => resolved,
        // Fallback is the original lexical registration. A detached worker has
        // only private data and can never publish stale bases after timeout.
        _ => registrations,
    }
}

// Only local language servers may interpret file:// bases on this machine.
// A remote root with the same spelling must never resolve through local links.
async fn parse_server_registrations(
    params: Option<Value>,
    workspace_root_uri: String,
    local_filesystem: bool,
) -> std::result::Result<ParsedRegistrations, String> {
    let registrations = parse_registrations(params.as_ref(), &workspace_root_uri)?;
    if !local_filesystem
        || !registrations
            .iter()
            .any(|(_, cap)| cap.watched_files.is_some())
    {
        return Ok(registrations);
    }
    Ok(try_resolve_registration_bases(
        registrations,
        WATCH_BASE_RESOLUTION_SLOTS.clone(),
        WATCH_BASE_RESOLUTION_TIMEOUT,
        |mut registrations| {
            for (_, capability) in &mut registrations {
                for watcher in capability.watched_files.iter_mut().flatten() {
                    watcher.canonical_base_uri = watcher
                        .base_uri
                        .to_file_path()
                        .ok()
                        .and_then(|path| std::fs::canonicalize(path).ok())
                        .and_then(|path| url::Url::from_file_path(path).ok());
                }
            }
            registrations
        },
    )
    .await)
}

// Shared only by client clones, never by the dispatcher itself. Cancellation
// asks the dispatcher to leave its loop and run the same cleanup/Stopped path
// as EOF; aborting the task here could discard the final status notification.
struct DispatcherLifetime(Option<oneshot::Sender<()>>);

impl Drop for DispatcherLifetime {
    fn drop(&mut self) {
        if let Some(cancel) = self.0.take() {
            let _ = cancel.send(());
        }
    }
}

/// A single LSP server client.
///
/// The client is cheaply cloneable: all mutable protocol state is already
/// internally synchronized. The daemon can therefore release its outer client
/// mutex before awaiting a slow language-server request.
#[derive(Clone)]
pub struct LspClient {
    file_operation_root: String,
    _dispatcher: Arc<DispatcherLifetime>,
    transport: Arc<Mutex<LspTransport>>,
    next_id: Arc<AtomicI64>,
    /// Pending requests: jsonrpc id -> oneshot sender
    pending: Arc<Mutex<HashMap<i64, oneshot::Sender<Value>>>>,
    /// Newest in-flight request per latest-wins feature key, stored as
    /// (editor sequence, jsonrpc id). Recency is judged by the editor
    /// sequence: task spawn order does not guarantee wire order.
    latest_requests: Arc<Mutex<HashMap<String, (u64, i64)>>>,
    /// Server capabilities after initialize
    pub capabilities: Arc<Mutex<Option<ServerCapabilities>>>,
    /// Cached code actions for execute
    cached_actions: Arc<Mutex<CodeActionCache>>,
    /// Latest completion generation and its raw items for resolve.
    cached_completions: Arc<Mutex<CompletionCache>>,
    completion_generation: Arc<AtomicU64>,
    /// Document and reply identity for code-lens execution.
    cached_code_lenses: Arc<Mutex<CodeLensCache>>,
    /// Previous semantic-token result and raw data, updated atomically per URI.
    semtok_cache: Arc<Mutex<HashMap<String, SemanticTokenCache>>>,
    /// Full and delta requests for one URI must never mutate the cache out of
    /// order. Different documents can still be processed concurrently.
    semtok_uri_locks: Arc<Mutex<HashMap<String, Arc<Mutex<()>>>>>,
    /// Capabilities dynamically registered by the server. Watched-file
    /// registrations retain their IDs, event masks and glob options so each
    /// server receives only the filesystem events it requested.
    dynamic_registrations: Arc<Mutex<DynamicRegistrations>>,
    /// Whether the server negotiated incremental document sync. Cached after
    /// initialize so every keystroke does not re-lock the capability mutex.
    incremental_sync: Arc<AtomicBool>,
    /// Settings served through `workspace/configuration`. Kept mutable so a
    /// config reload can update a running language server.
    settings: Arc<RwLock<Value>>,
    /// Recent change notifications, used to collapse duplicate writes from
    /// Vim's save hook and the platform watcher. Create/delete edges invalidate
    /// this cache even when the server's registration filters them out.
    watched_file_notifications: Arc<Mutex<HashMap<String, Instant>>>,
    alive: Arc<AtomicBool>,
    server_name: String,
}

#[derive(Debug)]
#[allow(dead_code)]
pub enum ServerEvent {
    Diagnostics {
        uri: String,
        diagnostics: Vec<types::DiagnosticItem>,
    },
    LogMessage {
        level: String,
        message: String,
    },
    ShowMessage {
        level: String,
        message: String,
    },
    ApplyEdit {
        id: Value,
        edit: types::WorkspaceEdit,
    },
    /// Server asked the user to pick one of `actions`; the editor must answer
    /// through `respond_to_server` with the chosen item (or null).
    ShowMessageRequest {
        id: Value,
        level: String,
        message: String,
        actions: Vec<String>,
    },
    /// Server asked the editor to open a document.
    ShowDocument {
        uri: String,
        external: bool,
        take_focus: bool,
        selection: Option<types::RangeItem>,
    },
    /// Server invalidated cached feature results; `what` is one of
    /// "semanticTokens", "inlayHint", "codeLens", or "diagnostics".
    Refresh {
        what: String,
    },
    Progress {
        token: String,
        kind: String,
        title: String,
        message: String,
        percentage: Option<u64>,
    },
    Stopped {
        message: String,
    },
}

impl LspClient {
    /// Start a new LSP server and perform the initialize handshake.
    /// Returns (client, server_events_receiver) — the receiver is separate
    /// to avoid holding the client lock while waiting for server events.
    #[allow(clippy::too_many_arguments)]
    pub async fn start(
        server_name: &str,
        cmd: &str,
        args: &[String],
        root_uri: &str,
        root_path: &str,
        process_cwd: Option<&str>,
        init_options: Option<Value>,
        settings: Option<Value>,
        client_process_id: Option<u32>,
    ) -> Result<(Self, mpsc::Receiver<ServerEvent>)> {
        let (transport, mut incoming) = LspTransport::spawn(cmd, args, process_cwd)?;

        let transport = Arc::new(Mutex::new(transport));
        let pending: Arc<Mutex<HashMap<i64, oneshot::Sender<Value>>>> =
            Arc::new(Mutex::new(HashMap::new()));
        let capabilities: Arc<Mutex<Option<ServerCapabilities>>> = Arc::new(Mutex::new(None));

        let (event_tx, event_rx) = mpsc::channel::<ServerEvent>(256);

        // Spawn message dispatcher
        let pending_clone = pending.clone();
        let transport_clone = transport.clone();
        let event_tx_clone = event_tx.clone();
        let settings = Arc::new(RwLock::new(settings.unwrap_or_else(|| json!({}))));
        let settings_clone = settings.clone();
        let dynamic_registrations = Arc::new(Mutex::new(DynamicRegistrations::default()));
        let dynamic_registrations_clone = dynamic_registrations.clone();
        let cached_code_lenses = Arc::new(Mutex::new(CodeLensCache::default()));
        let code_lenses_clone = cached_code_lenses.clone();
        let alive = Arc::new(AtomicBool::new(true));
        let alive_clone = alive.clone();
        let workspace_root = Arc::new((root_uri.to_string(), root_path.to_string()));
        // Deferred-reply requests (applyEdit, showMessageRequest) forward to
        // an editor that only starts draining events after initialize
        // completes; until then they must be answered inline or a server that
        // blocks initialize on the answer deadlocks startup.
        let editor_ready = Arc::new(AtomicBool::new(false));
        let editor_ready_clone = editor_ready.clone();
        let (cancel_dispatcher, cancelled) = oneshot::channel();
        tokio::spawn(async move {
            let dispatch = async {
                while let Some(msg) = incoming.recv().await {
                    // Is it a response?
                    if let Some(id) = msg.get("id") {
                        if msg.get("method").is_some() {
                            // Retire executable lenses before forwarding the refresh
                            // or acknowledging it. A pending resolve can resume as
                            // soon as the dispatcher reads its next response.
                            if msg.get("method").and_then(Value::as_str)
                                == Some("workspace/codeLens/refresh")
                            {
                                code_lenses_clone.lock().await.invalidate();
                            }
                            // Server request (e.g. workspace/applyEdit)
                            handle_server_request(
                                &msg,
                                &transport_clone,
                                &event_tx_clone,
                                &settings_clone,
                                &dynamic_registrations_clone,
                                &workspace_root,
                                &editor_ready_clone,
                                client_process_id.is_some(),
                            )
                            .await;
                        } else {
                            // Response to our request
                            let id = id.as_i64().unwrap_or(0);
                            let mut map = pending_clone.lock().await;
                            if let Some(tx) = map.remove(&id) {
                                let _ = tx.send(msg);
                            }
                        }
                    } else if let Some(method) = msg.get("method").and_then(|m| m.as_str()) {
                        // Server notification
                        handle_server_notification(method, &msg, &event_tx_clone).await;
                    }
                }
            };
            tokio::select! {
                _ = cancelled => {},
                _ = dispatch => {},
            }

            alive_clone.store(false, Ordering::Release);
            // Dropping every sender wakes all pending requests immediately with
            // a disconnect error instead of making them wait for their timeout.
            pending_clone.lock().await.clear();
            {
                let mut transport = transport_clone.lock().await;
                if let Err(error) = transport.terminate().await {
                    eprintln!("[simplecc] failed to reap disconnected language server: {error}");
                }
            }
            // A slow editor must not keep the server/pipe resources alive
            // while waiting to deliver its final status.
            drop(transport_clone);
            drop(incoming);
            let _ = event_tx_clone
                .send(ServerEvent::Stopped {
                    message: "language server connection closed".to_string(),
                })
                .await;
        });

        let mut client = Self {
            file_operation_root: root_uri.to_string(),
            _dispatcher: Arc::new(DispatcherLifetime(Some(cancel_dispatcher))),
            transport,
            next_id: Arc::new(AtomicI64::new(1)),
            pending,
            latest_requests: Arc::new(Mutex::new(HashMap::new())),
            capabilities,
            cached_actions: Arc::new(Mutex::new(CodeActionCache::default())),
            cached_completions: Arc::new(Mutex::new(CompletionCache::default())),
            completion_generation: Arc::new(AtomicU64::new(0)),
            cached_code_lenses,
            semtok_cache: Arc::new(Mutex::new(HashMap::new())),
            semtok_uri_locks: Arc::new(Mutex::new(HashMap::new())),
            dynamic_registrations,
            incremental_sync: Arc::new(AtomicBool::new(false)),
            settings,
            watched_file_notifications: Arc::new(Mutex::new(HashMap::new())),
            alive,
            server_name: server_name.to_string(),
        };

        // Initialize
        if let Err(error) = client
            .initialize(root_uri, root_path, init_options, client_process_id)
            .await
        {
            client.mark_dead().await;
            if let Err(terminate_error) = client.terminate_transport().await {
                eprintln!(
                    "[simplecc] failed to clean up {server_name} after initialization error: {terminate_error}"
                );
            }
            return Err(error);
        }
        editor_ready.store(true, Ordering::Release);

        Ok((client, event_rx))
    }

    fn next_request_id(&self) -> i64 {
        self.next_id.fetch_add(1, Ordering::SeqCst)
    }

    pub fn is_alive(&self) -> bool {
        self.alive.load(Ordering::Acquire)
    }

    async fn mark_dead(&self) {
        self.alive.store(false, Ordering::Release);
        self.pending.lock().await.clear();
        self.cached_actions.lock().await.invalidate();
    }

    async fn terminate_transport(&self) -> Result<()> {
        self.transport.lock().await.terminate().await
    }

    /// Send a JSON-RPC request and wait for response.
    pub async fn request(&self, method: &str, params: Value) -> Result<Value> {
        self.request_with_timeout(method, params, REQUEST_TIMEOUT)
            .await
    }

    /// Send a JSON-RPC request with a feature-specific timeout. Timed-out
    /// requests are removed from the pending map and cancelled at the server,
    /// preventing leaked senders and very late responses from accumulating.
    pub async fn request_with_timeout(
        &self,
        method: &str,
        params: Value,
        timeout: Duration,
    ) -> Result<Value> {
        match self
            .request_with_timeout_inner(None, None, method, params, timeout)
            .await?
        {
            Some(result) => Ok(result),
            None => bail!("non-superseding request was unexpectedly cancelled: {method}"),
        }
    }

    /// Send a request where only the newest request for `key` is useful.
    /// `seq` is the editor's monotonically increasing request id; it decides
    /// which of two racing requests is newer. Starting a replacement drops the
    /// previous response channel and emits `$/cancelRequest`. Superseded calls
    /// return `Ok(None)` without producing a daemon error event.
    async fn request_latest_with_timeout(
        &self,
        key: &str,
        seq: u64,
        method: &str,
        params: Value,
        timeout: Duration,
    ) -> Result<Option<Value>> {
        self.request_with_timeout_inner(Some((key, seq)), None, method, params, timeout)
            .await
    }

    async fn send_message(&self, msg: &Value) -> Result<()> {
        if !self.is_alive() {
            bail!("language server {} is not running", self.server_name);
        }
        let result = {
            let mut transport = self.transport.lock().await;
            transport.send(msg).await
        };
        if result.is_err() {
            self.mark_dead().await;
            let _ = self.terminate_transport().await;
        }
        result
    }

    /// Validate immediately before writing a CodeLens or code-action command, after all
    /// pending-map and transport waits. The transport is acquired first so a
    /// document change can invalidate the cache while a busy transport is
    /// delaying us. Keep the cache guard only until the write completes, never
    /// while awaiting the server response. Lifecycle paths release their cache
    /// guard before taking the transport, so they cannot reverse this order.
    async fn send_execution_message(
        &self,
        msg: &Value,
        identity: ExecutionIdentity<'_>,
    ) -> Result<()> {
        if !self.is_alive() {
            bail!("language server {} is not running", self.server_name);
        }
        let result = {
            let mut transport = self.transport.lock().await;
            match identity {
                ExecutionIdentity::CodeAction(generation, uri) => {
                    let cache = self.cached_actions.lock().await;
                    if !cache.matches(generation, uri) {
                        bail!("code actions changed before execution; request code actions again");
                    }
                    transport.send(msg).await
                }
                ExecutionIdentity::CodeLens(generation, uri) => {
                    let cache = self.cached_code_lenses.lock().await;
                    if !cache.matches(generation, uri) {
                        bail!("code lenses changed before execution; refresh code lenses");
                    }
                    transport.send(msg).await
                }
            }
        };
        if result.is_err() {
            self.mark_dead().await;
            let _ = self.terminate_transport().await;
        }
        result
    }

    async fn cancel_pending_request(&self, id: i64) {
        let removed = self.pending.lock().await.remove(&id).is_some();
        if !removed {
            return;
        }

        let cancel = json!({
            "jsonrpc": "2.0",
            "method": "$/cancelRequest",
            "params": { "id": id },
        });
        let _ = self.send_message(&cancel).await;
    }

    /// Remove `key` only if it still points at `id`. A false return means a
    /// newer request replaced this one while it was waiting for the server.
    async fn clear_latest_request(&self, key: &str, id: i64) -> bool {
        let mut latest = self.latest_requests.lock().await;
        if latest.get(key).map(|entry| entry.1) != Some(id) {
            return false;
        }
        latest.remove(key);
        true
    }

    async fn request_with_timeout_inner(
        &self,
        latest_key: Option<(&str, u64)>,
        execution_identity: Option<ExecutionIdentity<'_>>,
        method: &str,
        params: Value,
        timeout: Duration,
    ) -> Result<Option<Value>> {
        if !self.is_alive() {
            bail!("language server {} is not running", self.server_name);
        }
        let id = self.next_request_id();
        let msg = json!({
            "jsonrpc": "2.0",
            "id": id,
            "method": method,
            "params": params,
        });

        let (tx, rx) = oneshot::channel();
        self.pending.lock().await.insert(id, tx);

        // Hold the latest-request map while cancelling the previous request and
        // writing the replacement. This guarantees the server observes
        // request(old) -> cancel(old) -> request(new), never cancel-before-send.
        let send_result = if let Some((key, seq)) = latest_key {
            let mut latest = self.latest_requests.lock().await;
            if let Some(&(existing_seq, _)) = latest.get(key)
                && existing_seq > seq
            {
                // This task lost the spawn race: a request the editor
                // issued *later* is already in flight. Supersede this one
                // instead of cancelling the newer request.
                drop(latest);
                self.pending.lock().await.remove(&id);
                return Ok(None);
            }
            if let Some((_, previous_id)) = latest.insert(key.to_string(), (seq, id)) {
                self.cancel_pending_request(previous_id).await;
            }
            let result = self.send_message(&msg).await;
            if result.is_err() && latest.get(key).map(|entry| entry.1) == Some(id) {
                latest.remove(key);
            }
            result
        } else if let Some(identity) = execution_identity {
            self.send_execution_message(&msg, identity).await
        } else {
            self.send_message(&msg).await
        };

        if let Err(err) = send_result {
            self.pending.lock().await.remove(&id);
            return Err(err);
        }

        let resp = match tokio::time::timeout(timeout, rx).await {
            Ok(Ok(resp)) => resp,
            Ok(Err(err)) => {
                self.pending.lock().await.remove(&id);
                if let Some((key, _)) = latest_key
                    && !self.clear_latest_request(key, id).await
                {
                    return Ok(None);
                }
                if !self.is_alive() {
                    bail!(
                        "language server {} disconnected while waiting for {method}",
                        self.server_name
                    );
                }
                return Err(err.into());
            }
            Err(_) => {
                self.cancel_pending_request(id).await;
                if let Some((key, _)) = latest_key {
                    self.clear_latest_request(key, id).await;
                }
                bail!(
                    "LSP request timed out after {}ms: {}",
                    timeout.as_millis(),
                    method,
                );
            }
        };

        if let Some((key, _)) = latest_key
            && !self.clear_latest_request(key, id).await
        {
            return Ok(None);
        }

        if let Some(err) = resp.get("error") {
            bail!("LSP error: {}", err);
        }

        Ok(Some(resp.get("result").cloned().unwrap_or(Value::Null)))
    }

    /// Answer a server-initiated request whose result was produced by the
    /// editor, such as workspace/applyEdit or window/showMessageRequest.
    pub async fn respond_to_server(&self, id: Value, result: Value) -> Result<()> {
        let msg = json!({
            "jsonrpc": "2.0",
            "id": id,
            "result": result,
        });
        self.send_message(&msg).await
    }

    /// Send a JSON-RPC notification (no response expected).
    pub async fn notify(&self, method: &str, params: Value) -> Result<()> {
        let msg = json!({
            "jsonrpc": "2.0",
            "method": method,
            "params": params,
        });
        self.send_message(&msg).await
    }

    // ─── LSP Lifecycle ──────────────────────────────────────

    async fn initialize(
        &mut self,
        root_uri: &str,
        root_path: &str,
        init_options: Option<Value>,
        client_process_id: Option<u32>,
    ) -> Result<()> {
        let params = json!({
            // A remote server must not monitor the local daemon PID.  LSP
            // requires null when the client process is not on the same host.
            "processId": client_process_id,
            "clientInfo": {
                "name": "SimpleCC",
                "version": env!("CARGO_PKG_VERSION"),
            },
            "rootUri": root_uri,
            "rootPath": root_path,
            "capabilities": client_capabilities(),
            "initializationOptions": init_options.unwrap_or(Value::Null),
            "workspaceFolders": [{
                "uri": root_uri,
                "name": std::path::Path::new(root_path)
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("workspace")
            }],
        });

        // Initialization may block on first-run project indexing; give it far
        // more headroom than interactive feature requests.
        let result = self
            .request_with_timeout("initialize", params, Duration::from_secs(120))
            .await?;

        let init_result = serde_json::from_value::<InitializeResult>(result)?;
        let incremental = matches!(
            init_result.capabilities.text_document_sync,
            Some(TextDocumentSyncCapability::Kind(
                TextDocumentSyncKind::INCREMENTAL
            )) | Some(TextDocumentSyncCapability::Options(
                TextDocumentSyncOptions {
                    change: Some(TextDocumentSyncKind::INCREMENTAL),
                    ..
                }
            ))
        );
        self.incremental_sync.store(incremental, Ordering::Release);
        *self.capabilities.lock().await = Some(init_result.capabilities);

        self.notify("initialized", json!({})).await?;

        if crate::debug_enabled() {
            eprintln!("[simplecc] {} initialized", self.server_name);
        }
        Ok(())
    }

    pub async fn shutdown(&self) -> Result<()> {
        let protocol_result = if self.is_alive() {
            let shutdown_result = self
                .request_with_timeout("shutdown", Value::Null, Duration::from_secs(5))
                .await;
            let exit_result = self.notify("exit", Value::Null).await;
            shutdown_result.and(exit_result)
        } else {
            Ok(())
        };

        self.mark_dead().await;
        let terminate_result = self.terminate_transport().await;
        protocol_result.and(terminate_result)
    }

    // ─── Document Sync ──────────────────────────────────────

    /// Switch LanguageServer.jl to another Julia project environment.
    /// LanguageServer.jl reloads its project files and symbol store after the
    /// same custom notification used by the Julia VS Code extension.
    pub async fn julia_activate_environment(&self, env_path: &str) -> Result<()> {
        if self.server_name != "julia-lsp" {
            bail!("server {} is not Julia LanguageServer", self.server_name);
        }
        self.notify("julia/activateenvironment", json!({ "envPath": env_path }))
            .await
    }

    /// Ask LanguageServer.jl to rebuild its dependency symbol cache. Returns
    /// false for non-Julia clients so workspace watchers can broadcast safely.
    pub async fn refresh_julia_language_server(&self) -> Result<bool> {
        if self.server_name != "julia-lsp" {
            return Ok(false);
        }
        self.notify("julia/refreshLanguageServer", Value::Null)
            .await?;
        Ok(true)
    }

    /// Replace values returned by `workspace/configuration`, then notify the
    /// server so it can request and apply the new values.
    pub async fn did_change_configuration(&self, settings: Option<Value>) -> Result<()> {
        self.cached_actions.lock().await.invalidate();
        let settings = settings.unwrap_or_else(|| json!({}));
        *self.settings.write().await = settings.clone();
        self.notify(
            "workspace/didChangeConfiguration",
            json!({ "settings": settings }),
        )
        .await
    }

    pub async fn did_open(
        &self,
        uri: &str,
        language_id: &str,
        version: i32,
        text: &str,
    ) -> Result<()> {
        self.cached_code_lenses.lock().await.invalidate_uri(uri);
        self.cached_actions.lock().await.invalidate_uri(uri);
        self.notify(
            "textDocument/didOpen",
            json!({
                "textDocument": {
                    "uri": uri,
                    "languageId": language_id,
                    "version": version,
                    "text": text,
                }
            }),
        )
        .await
    }

    pub async fn did_change(
        &self,
        uri: &str,
        version: i32,
        text: Option<&str>,
        changes: Option<Vec<Value>>,
    ) -> Result<()> {
        // Text can change while codeLens/resolve is in flight. An editor-side
        // changedtick check at the original click cannot protect that await.
        self.cached_code_lenses.lock().await.invalidate_uri(uri);
        self.cached_actions.lock().await.invalidate_uri(uri);
        let content_changes = if let Some(changes) = changes {
            if self.incremental_sync.load(Ordering::Acquire) {
                json!(changes)
            } else if let Some(text) = text {
                json!([{ "text": text }])
            } else {
                json!([{ "text": "" }])
            }
        } else if let Some(text) = text {
            json!([{ "text": text }])
        } else {
            json!([{ "text": "" }])
        };

        self.notify(
            "textDocument/didChange",
            json!({
                "textDocument": { "uri": uri, "version": version },
                "contentChanges": content_changes
            }),
        )
        .await
    }

    pub async fn did_save(&self, uri: &str, text: Option<&str>) -> Result<()> {
        let mut params = json!({ "textDocument": { "uri": uri } });
        if let Some(t) = text {
            params["text"] = json!(t);
        }
        self.notify("textDocument/didSave", params).await
    }

    pub async fn did_change_watched_file(&self, uri: &str) -> Result<()> {
        self.did_change_watched_files(&[(uri.to_string(), 2)]).await
    }

    pub async fn did_change_watched_files(&self, changes: &[(String, u32)]) -> Result<()> {
        let changes: Vec<_> = {
            let registrations = self.dynamic_registrations.lock().await;
            let mut recent = self.watched_file_notifications.lock().await;
            let now = Instant::now();
            recent.retain(|_, seen| now.duration_since(*seen) < Duration::from_secs(2));
            changes
                .iter()
                .filter_map(|(uri, change_type)| {
                    // A recreated file is a new incarnation of the URI. Never
                    // debounce lifecycle edges, and invalidate writes before
                    // filtering: change-only registrations still need the next
                    // write after a delete/create that they did not subscribe to.
                    if *change_type != 2 {
                        recent.remove(uri);
                    }
                    if !registrations.matches_watched_file(uri, *change_type) {
                        return None;
                    }
                    if *change_type == 2 {
                        if recent.get(uri).is_some_and(|seen| {
                            now.duration_since(*seen) < Duration::from_millis(250)
                        }) {
                            return None;
                        }
                        recent.insert(uri.clone(), now);
                    }
                    Some(json!({ "uri": uri, "type": change_type }))
                })
                .collect()
        };
        if changes.is_empty() {
            return Ok(());
        }

        self.notify(
            "workspace/didChangeWatchedFiles",
            json!({ "changes": changes }),
        )
        .await
    }

    pub async fn did_close(&self, uri: &str) -> Result<()> {
        self.cached_code_lenses.lock().await.invalidate_uri(uri);
        self.cached_actions.lock().await.invalidate_uri(uri);
        let uri_lock = self.semantic_token_uri_lock(uri).await;
        let _guard = uri_lock.lock().await;
        self.semtok_cache.lock().await.remove(uri);
        self.semtok_uri_locks.lock().await.remove(uri);
        self.notify(
            "textDocument/didClose",
            json!({
                "textDocument": { "uri": uri }
            }),
        )
        .await
    }

    // ─── LSP Features ───────────────────────────────────────

    #[allow(clippy::too_many_arguments)]
    pub async fn completion(
        &self,
        seq: u64,
        uri: &str,
        line: u32,
        character: u32,
        max_items: usize,
        trigger_kind: u32,
        trigger_character: Option<&str>,
        sort_items: bool,
    ) -> Result<Option<(u64, Vec<types::CompletionItem>)>> {
        // Allocate at request start, not response time. If an older request
        // returns after a newer one, it must never replace the newer cache.
        let generation = self.completion_generation.fetch_add(1, Ordering::SeqCst) + 1;

        // Vim can cheaply infer punctuation-triggered requests, but only the
        // server knows which trigger characters it advertised. Downgrade an
        // unsupported trigger-character request to TriggerForIncompleteCompletions
        // so servers never receive an invalid CompletionContext.
        let mut effective_trigger_kind = trigger_kind.clamp(1, 3);
        let mut effective_trigger_character = trigger_character
            .filter(|value| !value.is_empty())
            .map(str::to_string);
        if effective_trigger_kind == 2 {
            let supported = match effective_trigger_character.as_deref() {
                Some(trigger) => {
                    let capabilities = self.capabilities.lock().await;
                    capabilities
                        .as_ref()
                        .and_then(|caps| caps.completion_provider.as_ref())
                        .and_then(|options| options.trigger_characters.as_ref())
                        .map(|characters| characters.iter().any(|value| value == trigger))
                        .unwrap_or(false)
                }
                None => false,
            };
            if !supported {
                effective_trigger_kind = 3;
                effective_trigger_character = None;
            }
        } else {
            effective_trigger_character = None;
        }

        let mut context = json!({
            "triggerKind": effective_trigger_kind,
        });
        if let Some(trigger) = effective_trigger_character {
            context["triggerCharacter"] = json!(trigger);
        }

        let request_key = format!("completion:{uri}");
        let result = match self
            .request_latest_with_timeout(
                &request_key,
                seq,
                "textDocument/completion",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                    "context": context,
                }),
                Duration::from_secs(3),
            )
            .await?
        {
            Some(result) => result,
            None => return Ok(None),
        };

        let mut items = if result.is_array() {
            serde_json::from_value::<Vec<lsp_types::CompletionItem>>(result)?
        } else if let Ok(list) = serde_json::from_value::<CompletionList>(result.clone()) {
            list.items
        } else {
            vec![]
        };
        // Rank before truncating. The server's array order carries no meaning;
        // its relevance ranking is in sortText, so cutting to max_items first
        // would discard exactly the candidates the user wants.
        if sort_items {
            types::rank_completion_items(&mut items);
        }
        items.truncate(max_items.clamp(1, 500));

        {
            let mut cache = self.cached_completions.lock().await;
            if generation >= cache.generation {
                cache.generation = generation;
                cache.items = items.clone();
            }
        }

        let normalized = items
            .iter()
            .enumerate()
            .map(|(idx, item)| types::from_lsp_completion_item(item, idx))
            .collect();

        Ok(Some((generation, normalized)))
    }

    /// Outer `None` means the request was superseded by a newer one and the
    /// reply must be skipped; inner `None` is a genuine empty hover.
    pub async fn hover(
        &self,
        seq: u64,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Option<Option<String>>> {
        let request_key = format!("hover:{uri}");
        let result = match self
            .request_latest_with_timeout(
                &request_key,
                seq,
                "textDocument/hover",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
                CURSOR_REQUEST_TIMEOUT,
            )
            .await?
        {
            Some(result) => result,
            None => return Ok(None),
        };

        if result.is_null() {
            return Ok(Some(None));
        }

        let hover: Hover = serde_json::from_value(result)?;
        let text: String = match hover.contents {
            HoverContents::Scalar(mc) => match mc {
                MarkedString::String(s) => s,
                MarkedString::LanguageString(ls) => {
                    format!("```{}\n{}\n```", ls.language, ls.value)
                }
            },
            HoverContents::Array(arr) => arr
                .into_iter()
                .map(|mc| match mc {
                    MarkedString::String(s) => s,
                    MarkedString::LanguageString(ls) => {
                        format!("```{}\n{}\n```", ls.language, ls.value)
                    }
                })
                .collect::<Vec<_>>()
                .join("\n\n"),
            HoverContents::Markup(mc) => mc.value,
        };
        Ok(Some(Some(text)))
    }

    pub async fn definition(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Vec<types::Location>> {
        let result = self
            .request(
                "textDocument/definition",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
            )
            .await?;

        let mut locations = parse_locations(result)?;

        // Some language servers expose navigable file references as document
        // links instead of definitions. LanguageServer.jl does this for paths
        // in `include("file.jl")`, so a definition-only client otherwise reports
        // "No definition found" even though the server knows the target file.
        // Keep this as a fallback so normal symbol definitions always win.
        if locations.is_empty() {
            match self.document_link_at(uri, line, character).await {
                Ok(Some(location)) => locations.push(location),
                Ok(None) => {}
                // Not every server implements document links. An unsupported
                // fallback must preserve the original empty definition result.
                Err(err) => {
                    eprintln!("[simplecc] document-link definition fallback unavailable: {err}")
                }
            }
        }

        Ok(locations)
    }

    /// Return a file document-link at the cursor, or the nearest one on the
    /// same line. The same-line fallback lets `gd` work from the `include`
    /// function name as well as from its quoted path.
    async fn document_link_at(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Option<types::Location>> {
        let result = self
            .request(
                "textDocument/documentLink",
                json!({
                    "textDocument": { "uri": uri },
                }),
            )
            .await?;

        if result.is_null() {
            return Ok(None);
        }

        let links: Vec<DocumentLink> = serde_json::from_value(result)?;
        Ok(select_document_link(&links, line, character))
    }

    pub async fn references(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Vec<types::Location>> {
        let result = self
            .request(
                "textDocument/references",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                    "context": { "includeDeclaration": true },
                }),
            )
            .await?;

        parse_locations(result)
    }

    pub async fn code_action(
        &self,
        generation: u64,
        uri: &str,
        range: (u32, u32, u32, u32),
        diag_json: Value,
        diagnostic_server: Option<&str>,
    ) -> Result<Vec<types::CodeAction>> {
        if diagnostic_server.is_some_and(|server| server != self.server_name) {
            bail!("diagnostic publisher is not the active code-action provider");
        }
        if !self.cached_actions.lock().await.begin(generation, uri) {
            bail!("stale code action request identity");
        }
        let (line, character, end_line, end_character) = range;
        // The editor sends its own flat diagnostic shape, not
        // `lsp_types::Diagnostic`; converting it is what makes
        // diagnostic-bound quickfix actions reachable at all. The failure is
        // never swallowed — a silently emptied context is indistinguishable
        // from a server that has nothing to offer.
        let (mut diagnostics, problems) = types::parse_context_diagnostics(&diag_json);
        for problem in &problems {
            eprintln!("[simplecc] unreadable code-action context diagnostic: {problem}");
        }

        let target = if diagnostic_server.is_some() {
            if !problems.is_empty() {
                bail!("malformed targeted diagnostic");
            }
            let [diagnostic] = diagnostics.as_slice() else {
                bail!("expected exactly one diagnostic");
            };
            let span = diagnostic.range;
            if (
                span.start.line,
                span.start.character,
                span.end.line,
                span.end.character,
            ) != range
            {
                bail!("diagnostic does not match the requested range");
            }
            Some(diagnostic)
        } else {
            // General range requests can merge multiple publishers. Never
            // forward private payloads to an unverified provider.
            for diagnostic in &mut diagnostics {
                diagnostic.data = None;
            }
            None
        };
        let mut context = json!({ "diagnostics": diagnostics });
        if target.is_some() {
            context["only"] = json!(["quickfix"]);
        }
        let result = self
            .request(
                "textDocument/codeAction",
                json!({
                    "textDocument": { "uri": uri },
                    "range": {
                        "start": { "line": line, "character": character },
                        "end": { "line": end_line, "character": end_character },
                    },
                    "context": context,
                }),
            )
            .await?;

        let mut cached: Vec<lsp_types::CodeActionOrCommand> = if result.is_null() {
            vec![]
        } else {
            serde_json::from_value(result)?
        };
        if let Some(target) = target {
            // Servers may return unrelated actions even for an exact range.
            // Filter before assigning indices so the menu and cache agree.
            cached.retain(|entry| {
                let lsp_types::CodeActionOrCommand::CodeAction(action) = entry else {
                    return false;
                };
                action.disabled.is_none()
                    && action.kind.as_ref().is_none_or(|kind| {
                        kind.as_str() == "quickfix" || kind.as_str().starts_with("quickfix.")
                    })
                    && action.diagnostics.as_ref().is_none_or(|entries| {
                        entries.is_empty()
                            || entries.iter().any(|d| {
                                d.range == target.range
                                    && d.code == target.code
                                    && d.source == target.source
                                    && d.message == target.message
                            })
                    })
            });
        }
        let actions = cached
            .iter()
            .enumerate()
            .map(|(index, action)| match action {
                lsp_types::CodeActionOrCommand::Command(command) => types::CodeAction {
                    title: command.title.clone(),
                    kind: None,
                    index,
                },
                lsp_types::CodeActionOrCommand::CodeAction(action) => types::CodeAction {
                    title: action.title.clone(),
                    kind: action.kind.as_ref().map(|kind| kind.as_str().to_string()),
                    index,
                },
            })
            .collect();

        if !self
            .cached_actions
            .lock()
            .await
            .replace(generation, uri, cached)
        {
            bail!("code actions changed while awaiting reply");
        }
        Ok(actions)
    }

    /// Saving must never run commands or edit another document. Ask only for
    /// organizeImports and resolve a single, unambiguous edit-only action.
    pub async fn organize_imports(&self, uri: &str) -> Result<Vec<types::TextEdit>> {
        let result = self.request("textDocument/codeAction", json!({
            "textDocument": {"uri": uri},
            "range": {"start": {"line": 0, "character": 0},
                      "end": {"line": 0, "character": 0}},
            "context": {"diagnostics": [], "only": ["source.organizeImports"], "triggerKind": 1},
        })).await?;
        let actions: Vec<lsp_types::CodeActionOrCommand> = if result.is_null() {
            vec![]
        } else {
            serde_json::from_value(result)?
        };
        let mut candidates = vec![];
        for item in actions {
            if matches!(&item, lsp_types::CodeActionOrCommand::Command(_)) {
                bail!("save refuses command-only organizeImports; use CodeAction manually");
            }
            if let lsp_types::CodeActionOrCommand::CodeAction(action) = item {
                let kind = action.kind.as_ref().map(|k| k.as_str()).unwrap_or("");
                if (kind == "source.organizeImports" || kind.starts_with("source.organizeImports."))
                    && action.disabled.is_none()
                {
                    candidates.push(action);
                }
            }
        }
        if candidates.is_empty() {
            return Ok(vec![]);
        }
        if candidates.len() != 1 {
            bail!("ambiguous organizeImports actions; use CodeAction manually");
        }
        let mut action = candidates.remove(0);
        if action.edit.is_none() && action.command.is_none() {
            action = serde_json::from_value(
                self.request("codeAction/resolve", serde_json::to_value(&action)?)
                    .await?,
            )?;
        }
        let resolved_kind = action.kind.as_ref().map(|kind| kind.as_str()).unwrap_or("");
        if action.disabled.is_some()
            || !(resolved_kind == "source.organizeImports"
                || resolved_kind.starts_with("source.organizeImports."))
        {
            bail!("resolved action is not an enabled organizeImports action");
        }
        if action.command.is_some() {
            bail!("save refuses organizeImports server commands; use CodeAction manually");
        }
        let Some(edit) = action.edit else {
            return Ok(vec![]);
        };
        let flat = types::from_lsp_workspace_edit(&edit);
        if flat.operations.iter().any(|operation| {
            !matches!(operation,
            types::WorkspaceOperation::Edit { uri: target, .. } if target == uri)
        }) || flat.changes.iter().any(|change| change.uri != uri)
        {
            bail!("save refuses cross-file organizeImports edits");
        }
        Ok(flat
            .changes
            .into_iter()
            .flat_map(|change| change.edits)
            .collect())
    }

    pub async fn execute_code_action(
        &self,
        generation: u64,
        uri: &str,
        index: usize,
    ) -> Result<Option<types::WorkspaceEdit>> {
        if !self.is_alive() {
            bail!("language server is not running; request code actions again");
        }
        // Clone before awaiting so a slow command never holds the cache mutex
        // or blocks a newer code-action response.
        let action = self
            .cached_actions
            .lock()
            .await
            .action(generation, uri, index)?;

        let (workspace_edit, command) = match action {
            lsp_types::CodeActionOrCommand::Command(command) => (None, Some(command)),
            lsp_types::CodeActionOrCommand::CodeAction(action) => {
                // Servers may defer the edit/command to codeAction/resolve. A
                // server without resolve support keeps the original action so
                // the caller still gets the old "no edit" outcome, not an error.
                let action = if action.edit.is_none() && action.command.is_none() {
                    match self
                        .request("codeAction/resolve", serde_json::to_value(&action)?)
                        .await
                    {
                        Ok(resolved) => serde_json::from_value::<lsp_types::CodeAction>(resolved)
                            .unwrap_or(action),
                        Err(error) => {
                            eprintln!("[simplecc] codeAction/resolve failed: {error}");
                            action
                        }
                    }
                } else {
                    action
                };
                (
                    action.edit.as_ref().map(types::from_lsp_workspace_edit),
                    action.command,
                )
            }
        };

        if !self.is_alive() || !self.cached_actions.lock().await.matches(generation, uri) {
            bail!("code actions changed while resolving; request code actions again");
        }
        if let Some(command) = command {
            let result = self
                .request_with_timeout_inner(
                    None,
                    Some(ExecutionIdentity::CodeAction(generation, uri)),
                    "workspace/executeCommand",
                    json!({
                        "command": command.command,
                        "arguments": command.arguments,
                    }),
                    EXECUTE_COMMAND_TIMEOUT,
                )
                .await?
                .ok_or_else(|| anyhow::anyhow!("code action execution was cancelled"))?;
            if !self.is_alive() || !self.cached_actions.lock().await.matches(generation, uri) {
                bail!("code actions changed during execution");
            }
            if workspace_edit.is_none()
                && let Ok(edit) = serde_json::from_value::<lsp_types::WorkspaceEdit>(result)
            {
                return Ok(Some(types::from_lsp_workspace_edit(&edit)));
            }
        }

        Ok(workspace_edit)
    }

    pub async fn formatting(
        &self,
        uri: &str,
        tab_size: u32,
        insert_spaces: bool,
    ) -> Result<Vec<types::TextEdit>> {
        let result = self
            .request(
                "textDocument/formatting",
                json!({
                    "textDocument": { "uri": uri },
                    "options": {
                        "tabSize": tab_size,
                        "insertSpaces": insert_spaces,
                    },
                }),
            )
            .await?;

        if result.is_null() {
            return Ok(vec![]);
        }

        let edits: Vec<lsp_types::TextEdit> = serde_json::from_value(result)?;
        Ok(edits
            .iter()
            .map(|e| types::TextEdit {
                line: e.range.start.line,
                character: e.range.start.character,
                end_line: e.range.end.line,
                end_character: e.range.end.character,
                new_text: e.new_text.clone(),
            })
            .collect())
    }

    /// The advertised capabilities the editor itself has to branch on.
    ///
    /// Vim cannot ask a running server anything synchronously, and its native
    /// extension points have to decide *before* issuing a request whether the
    /// server can answer at all: 'formatexpr' must hand `gq` back to Vim's own
    /// formatter rather than report an error at a server that never offered
    /// range formatting, and 'tagfunc' must fall back to the tags file rather
    /// than swallow a CTRL-] the server cannot resolve. `:SimpleCCHealth`
    /// reports the same set, which is otherwise invisible from the editor.
    pub async fn editor_capabilities(&self) -> Value {
        let caps = self.capabilities.lock().await;
        let Some(caps) = caps.as_ref() else {
            return json!({});
        };
        json!({
            "completion": caps.completion_provider.is_some(),
            "definition": provides(&caps.definition_provider),
            "references": provides(&caps.references_provider),
            "workspace_symbol": provides(&caps.workspace_symbol_provider),
            "call_hierarchy": !matches!(
                caps.call_hierarchy_provider,
                None | Some(lsp_types::CallHierarchyServerCapability::Simple(false))
            ),
            "document_highlight": provides(&caps.document_highlight_provider),
            "linked_editing": !matches!(
                caps.linked_editing_range_provider,
                None | Some(lsp_types::LinkedEditingRangeServerCapabilities::Simple(false))
            ),
            "hover": match caps.hover_provider {
                Some(lsp_types::HoverProviderCapability::Simple(on)) => on,
                Some(lsp_types::HoverProviderCapability::Options(_)) => true,
                None => false,
            },
            "rename": provides(&caps.rename_provider),
            "code_action": match caps.code_action_provider {
                Some(lsp_types::CodeActionProviderCapability::Simple(on)) => on,
                Some(lsp_types::CodeActionProviderCapability::Options(_)) => true,
                None => false,
            },
            "formatting": provides(&caps.document_formatting_provider),
            "range_formatting": provides(&caps.document_range_formatting_provider),
            "inlay_hint": provides(&caps.inlay_hint_provider),
            "semantic_tokens": caps.semantic_tokens_provider.is_some(),
        })
    }

    /// Format one range instead of the whole document.
    ///
    /// Gated on the advertised capability rather than left to fail as a
    /// -32601: a server without range formatting must not silently reformat
    /// the entire buffer when the user selected six lines.
    #[allow(clippy::too_many_arguments)]
    pub async fn range_formatting(
        &self,
        uri: &str,
        start_line: u32,
        start_character: u32,
        end_line: u32,
        end_character: u32,
        tab_size: u32,
        insert_spaces: bool,
    ) -> Result<Vec<types::TextEdit>> {
        {
            let caps = self.capabilities.lock().await;
            let supported = caps.as_ref().is_some_and(|caps| {
                matches!(
                    caps.document_range_formatting_provider,
                    Some(OneOf::Left(true)) | Some(OneOf::Right(_))
                )
            });
            if !supported {
                bail!("the language server does not support range formatting");
            }
        }

        let result = self
            .request(
                "textDocument/rangeFormatting",
                json!({
                    "textDocument": { "uri": uri },
                    "range": {
                        "start": { "line": start_line, "character": start_character },
                        "end": { "line": end_line, "character": end_character },
                    },
                    "options": {
                        "tabSize": tab_size,
                        "insertSpaces": insert_spaces,
                    },
                }),
            )
            .await?;

        if result.is_null() {
            return Ok(vec![]);
        }

        let edits: Vec<lsp_types::TextEdit> = serde_json::from_value(result)?;
        Ok(edits.iter().map(types::from_lsp_text_edit).collect())
    }

    /// Validate a rename position before prompting the user. `Ok(None)` means
    /// the server rejected the position (or answered null).
    pub async fn prepare_rename(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Option<types::PrepareRenameItem>> {
        let supported = {
            let caps = self.capabilities.lock().await;
            caps.as_ref().is_some_and(|caps| {
                matches!(
                    caps.rename_provider,
                    Some(OneOf::Right(RenameOptions {
                        prepare_provider: Some(true),
                        ..
                    }))
                )
            })
        };
        if !supported {
            // Servers without prepare support still rename fine; report the
            // client-side default so the caller falls back to <cword>.
            return Ok(Some(types::PrepareRenameItem {
                line,
                character,
                end_line: line,
                end_character: character,
                placeholder: None,
                default_behavior: true,
            }));
        }

        let result = self
            .request(
                "textDocument/prepareRename",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
            )
            .await?;

        if result.is_null() {
            return Ok(None);
        }

        // Range | { range, placeholder } | { defaultBehavior: true }
        if result
            .get("defaultBehavior")
            .and_then(Value::as_bool)
            .unwrap_or(false)
        {
            return Ok(Some(types::PrepareRenameItem {
                line,
                character,
                end_line: line,
                end_character: character,
                placeholder: None,
                default_behavior: true,
            }));
        }
        let placeholder = result
            .get("placeholder")
            .and_then(Value::as_str)
            .map(str::to_string);
        let range_value = result.get("range").cloned().unwrap_or(result);
        let range: Range = serde_json::from_value(range_value)?;
        Ok(Some(types::PrepareRenameItem {
            line: range.start.line,
            character: range.start.character,
            end_line: range.end.line,
            end_character: range.end.character,
            placeholder,
            default_behavior: false,
        }))
    }

    /// Static registration only: dynamicRegistration is explicitly false.
    /// Match the old URI (including directory filters) before sending anything.
    pub async fn matches_file_rename(&self, uri: &str, directory: bool, will: bool) -> bool {
        let Ok(uri) = url::Url::parse(uri) else {
            return false;
        };
        let Ok(root) = url::Url::parse(&self.file_operation_root) else {
            return false;
        };
        if relative_uri_path(&root, &uri).is_none() {
            return false;
        }
        let caps = self.capabilities.lock().await;
        let value = serde_json::to_value(caps.as_ref()).unwrap_or_default();
        let key = if will { "willRename" } else { "didRename" };
        let Some(filters) = value
            .pointer(&format!("/workspace/fileOperations/{key}/filters"))
            .and_then(Value::as_array)
        else {
            return false;
        };
        filters.iter().any(|filter| {
            if filter
                .get("scheme")
                .and_then(Value::as_str)
                .is_some_and(|scheme| scheme != uri.scheme())
            {
                return false;
            }
            let pattern = &filter["pattern"];
            if pattern["matches"]
                .as_str()
                .is_some_and(|kind| (kind == "folder") != directory)
            {
                return false;
            }
            let Some(glob) = pattern["glob"].as_str() else {
                return false;
            };
            let mut builder = GlobBuilder::new(glob);
            builder
                .literal_separator(true)
                .backslash_escape(false)
                .case_insensitive(
                    pattern
                        .pointer("/options/ignoreCase")
                        .and_then(Value::as_bool)
                        .unwrap_or(false),
                );
            let path = uri
                .to_file_path()
                .ok()
                .map(|p| p.to_string_lossy().replace('\\', "/"))
                .unwrap_or_else(|| uri.path().to_string());
            builder
                .build()
                .is_ok_and(|glob| glob.compile_matcher().is_match(path))
        })
    }

    pub async fn will_rename_files(
        &self,
        old: &str,
        new: &str,
    ) -> Result<Option<types::WorkspaceEdit>> {
        let result = self
            .request(
                "workspace/willRenameFiles",
                json!({"files": [{"oldUri": old, "newUri": new}]}),
            )
            .await?;
        if result.is_null() {
            return Ok(None);
        }
        // Versions must never be dropped by the normalized edit format.
        if result
            .get("documentChanges")
            .and_then(Value::as_array)
            .is_some_and(|ops| {
                ops.iter().any(|op| {
                    !op.pointer("/textDocument/version")
                        .unwrap_or(&Value::Null)
                        .is_null()
                })
            })
        {
            anyhow::bail!(
                "versioned rename edits require a version-aware preview; operation canceled"
            );
        }
        let edit: lsp_types::WorkspaceEdit = serde_json::from_value(result)?;
        Ok(Some(types::from_lsp_workspace_edit(&edit)))
    }

    pub async fn rename(
        &self,
        uri: &str,
        line: u32,
        character: u32,
        new_name: &str,
    ) -> Result<Option<types::WorkspaceEdit>> {
        let result = self
            .request(
                "textDocument/rename",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                    "newName": new_name,
                }),
            )
            .await?;

        if result.is_null() {
            return Ok(None);
        }

        let edit: lsp_types::WorkspaceEdit = serde_json::from_value(result)?;
        Ok(Some(types::from_lsp_workspace_edit(&edit)))
    }

    /// `Ok(None)` means superseded (skip the reply). An empty vector is a
    /// genuine "no signature here" answer that should close the popup.
    pub async fn signature_help(
        &self,
        seq: u64,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Option<Vec<types::SignatureInfo>>> {
        let request_key = format!("signatureHelp:{uri}");
        let result = match self
            .request_latest_with_timeout(
                &request_key,
                seq,
                "textDocument/signatureHelp",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
                Duration::from_secs(5),
            )
            .await?
        {
            Some(result) => result,
            None => return Ok(None),
        };

        if result.is_null() {
            return Ok(Some(vec![]));
        }

        let sh: SignatureHelp = serde_json::from_value(result)?;
        Ok(Some(types::from_lsp_signature_help(sh)))
    }

    pub async fn implementation(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Vec<types::Location>> {
        let result = self
            .request(
                "textDocument/implementation",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
            )
            .await?;
        parse_locations(result)
    }

    pub async fn type_definition(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Vec<types::Location>> {
        let result = self
            .request(
                "textDocument/typeDefinition",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
            )
            .await?;
        parse_locations(result)
    }

    pub async fn document_symbol(&self, uri: &str) -> Result<Vec<types::DocumentSymbolItem>> {
        let result = self
            .request(
                "textDocument/documentSymbol",
                json!({
                    "textDocument": { "uri": uri },
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        // Try DocumentSymbol[] first, then SymbolInformation[]
        if let Ok(syms) = serde_json::from_value::<Vec<lsp_types::DocumentSymbol>>(result.clone()) {
            return Ok(convert_doc_symbols(&syms));
        }
        if let Ok(infos) = serde_json::from_value::<Vec<lsp_types::SymbolInformation>>(result) {
            return Ok(infos
                .iter()
                .map(|i| types::DocumentSymbolItem {
                    name: i.name.clone(),
                    kind: types::symbol_kind_label(i.kind).to_string(),
                    detail: None,
                    line: i.location.range.start.line,
                    character: i.location.range.start.character,
                    end_line: i.location.range.end.line,
                    end_character: i.location.range.end.character,
                    children: vec![],
                })
                .collect());
        }
        Ok(vec![])
    }

    pub async fn workspace_symbol(
        &self,
        seq: u64,
        query: &str,
    ) -> Result<Option<Vec<types::DocumentSymbolItem>>> {
        // The live symbol picker fires one request per keystroke; only the
        // newest query is worth answering.
        let result = match self
            .request_latest_with_timeout(
                "workspaceSymbol",
                seq,
                "workspace/symbol",
                json!({
                    "query": query,
                }),
                CURSOR_REQUEST_TIMEOUT,
            )
            .await?
        {
            Some(result) => result,
            None => return Ok(None),
        };
        if result.is_null() {
            return Ok(Some(vec![]));
        }
        if let Ok(infos) = serde_json::from_value::<Vec<lsp_types::SymbolInformation>>(result) {
            return Ok(Some(
                infos
                    .iter()
                    .map(|i| types::DocumentSymbolItem {
                        name: i.name.clone(),
                        kind: types::symbol_kind_label(i.kind).to_string(),
                        detail: Some(i.location.uri.to_string()),
                        line: i.location.range.start.line,
                        character: i.location.range.start.character,
                        end_line: i.location.range.end.line,
                        end_character: i.location.range.end.character,
                        children: vec![],
                    })
                    .collect(),
            ));
        }
        Ok(Some(vec![]))
    }

    /// Find exact-name declarations in the server's workspace index. This is
    /// used only after a normal definition request fails, notably for Julia
    /// package symbols imported from tests with `using Package: symbol`.
    pub async fn workspace_symbol_locations(&self, query: &str) -> Result<Vec<types::Location>> {
        let result = self
            .request(
                "workspace/symbol",
                json!({
                    "query": query,
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }

        let infos: Vec<lsp_types::SymbolInformation> = serde_json::from_value(result)?;
        let mut locations: Vec<_> = infos
            .iter()
            .filter(|info| info.name == query)
            .map(|info| types::from_lsp_location(&info.location))
            .collect();
        locations.sort_by(|a, b| (&a.uri, a.line, a.character).cmp(&(&b.uri, b.line, b.character)));
        locations.dedup_by(|a, b| a.uri == b.uri && a.line == b.line && a.character == b.character);
        Ok(locations)
    }

    pub async fn document_highlight(
        &self,
        seq: u64,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Option<Vec<types::DocumentHighlightItem>>> {
        let request_key = format!("documentHighlight:{uri}");
        let result = match self
            .request_latest_with_timeout(
                &request_key,
                seq,
                "textDocument/documentHighlight",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
                CURSOR_REQUEST_TIMEOUT,
            )
            .await?
        {
            Some(result) => result,
            None => return Ok(None),
        };
        if result.is_null() {
            return Ok(Some(vec![]));
        }
        let highlights: Vec<lsp_types::DocumentHighlight> = serde_json::from_value(result)?;
        Ok(Some(
            highlights
                .iter()
                .map(|h| types::DocumentHighlightItem {
                    line: h.range.start.line,
                    character: h.range.start.character,
                    end_line: h.range.end.line,
                    end_character: h.range.end.character,
                    kind: types::highlight_kind_label(h.kind).to_string(),
                })
                .collect(),
        ))
    }

    pub async fn inlay_hints(
        &self,
        seq: u64,
        uri: &str,
        start_line: u32,
        end_line: u32,
    ) -> Result<Option<Vec<types::InlayHintItem>>> {
        let request_key = format!("inlayHint:{uri}");
        let result = match self
            .request_latest_with_timeout(
                &request_key,
                seq,
                "textDocument/inlayHint",
                json!({
                    "textDocument": { "uri": uri },
                    "range": {
                        "start": { "line": start_line, "character": 0 },
                        "end": { "line": end_line, "character": 0 },
                    },
                }),
                CURSOR_REQUEST_TIMEOUT,
            )
            .await?
        {
            Some(result) => result,
            None => return Ok(None),
        };
        if result.is_null() {
            return Ok(Some(vec![]));
        }
        let hints: Vec<lsp_types::InlayHint> = serde_json::from_value(result)?;
        Ok(Some(
            hints
                .iter()
                .map(|h| {
                    let label = match &h.label {
                        lsp_types::InlayHintLabel::String(s) => s.clone(),
                        lsp_types::InlayHintLabel::LabelParts(parts) => parts
                            .iter()
                            .map(|p| p.value.as_str())
                            .collect::<Vec<_>>()
                            .join(""),
                    };
                    let kind = match h.kind {
                        Some(lsp_types::InlayHintKind::TYPE) => "type",
                        Some(lsp_types::InlayHintKind::PARAMETER) => "parameter",
                        _ => "other",
                    };
                    types::InlayHintItem {
                        line: h.position.line,
                        character: h.position.character,
                        label,
                        kind: kind.to_string(),
                        padding_left: h.padding_left.unwrap_or(false),
                        padding_right: h.padding_right.unwrap_or(false),
                    }
                })
                .collect(),
        ))
    }

    pub async fn call_hierarchy_prepare(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Vec<types::CallHierarchyItem>> {
        let result = self
            .request(
                "textDocument/prepareCallHierarchy",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        let items: Vec<lsp_types::CallHierarchyItem> = serde_json::from_value(result)?;
        Ok(items.into_iter().map(convert_call_hierarchy_item).collect())
    }

    pub async fn call_hierarchy_incoming(
        &self,
        item: &lsp_types::CallHierarchyItem,
    ) -> Result<Vec<types::CallHierarchyCall>> {
        let result = self
            .request(
                "callHierarchy/incomingCalls",
                json!({
                    "item": item,
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        let calls: Vec<lsp_types::CallHierarchyIncomingCall> = serde_json::from_value(result)?;
        Ok(calls
            .into_iter()
            .map(|c| types::CallHierarchyCall {
                item: convert_call_hierarchy_item(c.from),
                from_ranges: c
                    .from_ranges
                    .iter()
                    .map(|r| types::RangeItem {
                        line: r.start.line,
                        character: r.start.character,
                        end_line: r.end.line,
                        end_character: r.end.character,
                    })
                    .collect(),
            })
            .collect())
    }

    pub async fn call_hierarchy_outgoing(
        &self,
        item: &lsp_types::CallHierarchyItem,
    ) -> Result<Vec<types::CallHierarchyCall>> {
        let result = self
            .request(
                "callHierarchy/outgoingCalls",
                json!({
                    "item": item,
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        let calls: Vec<lsp_types::CallHierarchyOutgoingCall> = serde_json::from_value(result)?;
        Ok(calls
            .into_iter()
            .map(|c| types::CallHierarchyCall {
                item: convert_call_hierarchy_item(c.to),
                from_ranges: c
                    .from_ranges
                    .iter()
                    .map(|r| types::RangeItem {
                        line: r.start.line,
                        character: r.start.character,
                        end_line: r.end.line,
                        end_character: r.end.character,
                    })
                    .collect(),
            })
            .collect())
    }

    pub async fn selection_range(
        &self,
        uri: &str,
        positions: &[(u32, u32)],
    ) -> Result<Vec<types::SelectionRangeItem>> {
        let pos_arr: Vec<_> = positions
            .iter()
            .map(|(l, c)| json!({"line": l, "character": c}))
            .collect();
        let result = self
            .request(
                "textDocument/selectionRange",
                json!({
                    "textDocument": { "uri": uri },
                    "positions": pos_arr,
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        let ranges: Vec<lsp_types::SelectionRange> = serde_json::from_value(result)?;
        Ok(ranges.iter().map(convert_selection_range).collect())
    }

    async fn get_semtok_legend(&self) -> (Vec<String>, Vec<String>) {
        let caps = self.capabilities.lock().await;
        let legend = caps
            .as_ref()
            .and_then(|c| c.semantic_tokens_provider.as_ref())
            .map(|p| match p {
                lsp_types::SemanticTokensServerCapabilities::SemanticTokensOptions(o) => &o.legend,
                lsp_types::SemanticTokensServerCapabilities::SemanticTokensRegistrationOptions(
                    o,
                ) => &o.semantic_tokens_options.legend,
            });
        let type_names: Vec<String> = legend
            .map(|l| {
                l.token_types
                    .iter()
                    .map(|t| t.as_str().to_string())
                    .collect()
            })
            .unwrap_or_default();
        let mod_names: Vec<String> = legend
            .map(|l| {
                l.token_modifiers
                    .iter()
                    .map(|m| m.as_str().to_string())
                    .collect()
            })
            .unwrap_or_default();
        (type_names, mod_names)
    }

    fn decode_raw_tokens(
        data: &[lsp_types::SemanticToken],
        type_names: &[String],
        mod_names: &[String],
    ) -> Vec<types::SemanticTokenItem> {
        let mut decoded = Vec::new();
        let mut line: u32 = 0;
        let mut start: u32 = 0;
        for token in data {
            if token.delta_line > 0 {
                line += token.delta_line;
                start = token.delta_start;
            } else {
                start += token.delta_start;
            }
            let token_type = type_names
                .get(token.token_type as usize)
                .cloned()
                .unwrap_or_else(|| format!("type_{}", token.token_type));
            let mut modifiers = Vec::new();
            for (i, name) in mod_names.iter().enumerate() {
                if token.token_modifiers_bitset & (1 << i) != 0 {
                    modifiers.push(name.clone());
                }
            }
            decoded.push(types::SemanticTokenItem {
                line,
                start,
                length: token.length,
                token_type,
                modifiers,
            });
        }
        decoded
    }

    pub async fn semantic_tokens_full(&self, uri: &str) -> Result<Vec<types::SemanticTokenItem>> {
        let uri_lock = self.semantic_token_uri_lock(uri).await;
        let _guard = uri_lock.lock().await;
        self.semantic_tokens_full_inner(uri).await
    }

    async fn semantic_token_uri_lock(&self, uri: &str) -> Arc<Mutex<()>> {
        let mut locks = self.semtok_uri_locks.lock().await;
        // A missing didClose (crashed server, forced buffer wipe) must not
        // leak one lock per URI forever; unused locks are safe to drop.
        if locks.len() > SEMTOK_CACHE_LIMIT * 2 {
            locks.retain(|_, lock| Arc::strong_count(lock) > 1);
        }
        locks
            .entry(uri.to_string())
            .or_insert_with(|| Arc::new(Mutex::new(())))
            .clone()
    }

    /// Insert into the semantic-token cache, evicting the least recently used
    /// entry once the cache outgrows `SEMTOK_CACHE_LIMIT` documents.
    async fn store_semtok_cache(
        &self,
        uri: &str,
        result_id: Option<String>,
        data: &[SemanticToken],
    ) {
        let mut cache = self.semtok_cache.lock().await;
        cache.insert(
            uri.to_string(),
            SemanticTokenCache {
                result_id,
                data: data.to_vec(),
                last_used: Instant::now(),
            },
        );
        while cache.len() > SEMTOK_CACHE_LIMIT {
            let Some(oldest) = cache
                .iter()
                .min_by_key(|(_, entry)| entry.last_used)
                .map(|(key, _)| key.clone())
            else {
                break;
            };
            cache.remove(&oldest);
        }
    }

    async fn semantic_tokens_full_inner(&self, uri: &str) -> Result<Vec<types::SemanticTokenItem>> {
        let result = self
            .request(
                "textDocument/semanticTokens/full",
                json!({
                    "textDocument": { "uri": uri },
                }),
            )
            .await?;
        if result.is_null() {
            self.semtok_cache.lock().await.remove(uri);
            return Ok(vec![]);
        }
        let tokens: lsp_types::SemanticTokens = serde_json::from_value(result)?;
        let (type_names, mod_names) = self.get_semtok_legend().await;

        self.store_semtok_cache(uri, tokens.result_id.clone(), &tokens.data)
            .await;

        Ok(Self::decode_raw_tokens(
            &tokens.data,
            &type_names,
            &mod_names,
        ))
    }

    pub async fn semantic_tokens_full_delta(
        &self,
        uri: &str,
    ) -> Result<Vec<types::SemanticTokenItem>> {
        let uri_lock = self.semantic_token_uri_lock(uri).await;
        let _guard = uri_lock.lock().await;

        let previous = self.semtok_cache.lock().await.get(uri).cloned();
        let (prev_id, previous_data) = match previous {
            Some(SemanticTokenCache {
                result_id: Some(result_id),
                data,
                ..
            }) => (result_id, data),
            _ => return self.semantic_tokens_full_inner(uri).await,
        };

        let result = self
            .request(
                "textDocument/semanticTokens/full/delta",
                json!({
                    "textDocument": { "uri": uri },
                    "previousResultId": prev_id,
                }),
            )
            .await;

        // On error, clear cache and fall back to full
        let result = match result {
            Ok(r) => r,
            Err(error) => {
                eprintln!("[simplecc] semantic-token delta request failed, retrying full: {error}");
                self.semtok_cache.lock().await.remove(uri);
                return self.semantic_tokens_full_inner(uri).await;
            }
        };
        if result.is_null() {
            self.semtok_cache.lock().await.remove(uri);
            return Ok(vec![]);
        }

        let (type_names, mod_names) = self.get_semtok_legend().await;

        // Try to parse as full response first, then as delta
        if let Ok(full) = serde_json::from_value::<lsp_types::SemanticTokens>(result.clone()) {
            // Server returned full tokens
            self.store_semtok_cache(uri, full.result_id.clone(), &full.data)
                .await;
            Ok(Self::decode_raw_tokens(&full.data, &type_names, &mod_names))
        } else if let Ok(delta) = serde_json::from_value::<lsp_types::SemanticTokensDelta>(result) {
            match apply_semantic_token_edits(&previous_data, &delta.edits) {
                Ok(data) => {
                    self.store_semtok_cache(uri, delta.result_id, &data).await;
                    Ok(Self::decode_raw_tokens(&data, &type_names, &mod_names))
                }
                Err(error) => {
                    eprintln!(
                        "[simplecc] invalid semantic-token delta, retrying full response: {error}"
                    );
                    self.semtok_cache.lock().await.remove(uri);
                    self.semantic_tokens_full_inner(uri).await
                }
            }
        } else {
            // Cannot parse response, fall back to full
            self.semtok_cache.lock().await.remove(uri);
            self.semantic_tokens_full_inner(uri).await
        }
    }

    pub async fn semantic_tokens_range(
        &self,
        uri: &str,
        start_line: u32,
        start_char: u32,
        end_line: u32,
        end_char: u32,
    ) -> Result<Vec<types::SemanticTokenItem>> {
        let result = self
            .request(
                "textDocument/semanticTokens/range",
                json!({
                    "textDocument": { "uri": uri },
                    "range": {
                        "start": { "line": start_line, "character": start_char },
                        "end": { "line": end_line, "character": end_char },
                    },
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        let tokens: lsp_types::SemanticTokens = serde_json::from_value(result)?;
        let (type_names, mod_names) = self.get_semtok_legend().await;
        Ok(Self::decode_raw_tokens(
            &tokens.data,
            &type_names,
            &mod_names,
        ))
    }

    pub async fn code_lens(
        &self,
        generation: u64,
        uri: &str,
    ) -> Result<Option<Vec<types::CodeLensItem>>> {
        // Retire executable indices at request time. A popup opened from the
        // previous reply must not run while another document is being queried.
        if !self.cached_code_lenses.lock().await.begin(generation, uri) {
            return Ok(None);
        }
        let result = match self
            .request_latest_with_timeout(
                "codeLens",
                generation,
                "textDocument/codeLens",
                json!({ "textDocument": { "uri": uri } }),
                REQUEST_TIMEOUT,
            )
            .await?
        {
            Some(result) => result,
            None => return Ok(None),
        };
        let lenses: Vec<lsp_types::CodeLens> = if result.is_null() {
            Vec::new()
        } else {
            serde_json::from_value(result)?
        };
        if !self
            .cached_code_lenses
            .lock()
            .await
            .replace(generation, uri, lenses.clone())
        {
            return Ok(None);
        }
        Ok(Some(
            lenses
                .iter()
                .enumerate()
                .map(|(idx, lens)| types::CodeLensItem {
                    line: lens.range.start.line,
                    character: lens.range.start.character,
                    end_line: lens.range.end.line,
                    end_character: lens.range.end.character,
                    command_title: lens.command.as_ref().map(|command| command.title.clone()),
                    index: idx,
                })
                .collect(),
        ))
    }

    pub async fn completion_resolve(
        &self,
        generation: u64,
        index: usize,
    ) -> Result<types::CompletionItem> {
        // Clone before awaiting: holding the cache mutex across an LSP round
        // trip blocks the next completion response from replacing the cache.
        let item = {
            let cached = self.cached_completions.lock().await;
            if cached.generation != generation {
                bail!(
                    "stale completion generation: requested {generation}, current {}",
                    cached.generation
                );
            }
            cached
                .items
                .get(index)
                .cloned()
                .ok_or_else(|| anyhow::anyhow!("invalid completion index"))?
        };
        let result = self
            .request_with_timeout(
                "completionItem/resolve",
                serde_json::to_value(&item)?,
                Duration::from_secs(5),
            )
            .await?;
        let mut resolved: lsp_types::CompletionItem = serde_json::from_value(result)?;

        // A resolve response may only fill deferred fields. Preserve edit and
        // insertion data from the original item when the server omits them.
        if resolved.insert_text.is_none() {
            resolved.insert_text = item.insert_text.clone();
        }
        if resolved.insert_text_format.is_none() {
            resolved.insert_text_format = item.insert_text_format;
        }
        if resolved.text_edit.is_none() {
            resolved.text_edit = item.text_edit.clone();
        }
        if resolved.additional_text_edits.is_none() {
            resolved.additional_text_edits = item.additional_text_edits.clone();
        }
        if resolved.commit_characters.is_none() {
            resolved.commit_characters = item.commit_characters.clone();
        }
        if resolved.detail.is_none() {
            resolved.detail = item.detail.clone();
        }
        if resolved.documentation.is_none() {
            resolved.documentation = item.documentation.clone();
        }

        Ok(types::from_lsp_completion_item(&resolved, index))
    }

    pub async fn execute_code_lens(
        &self,
        generation: u64,
        uri: &str,
        index: usize,
    ) -> Result<Option<types::WorkspaceEdit>> {
        // Clone before resolving so a server round trip never holds the cache
        // lock and blocks a newer code-lens response.
        let lens = self
            .cached_code_lenses
            .lock()
            .await
            .lens(generation, uri, index)?;
        // Resolve if no command yet
        let lens = if lens.command.is_none() {
            let resolved = self
                .request("codeLens/resolve", serde_json::to_value(&lens)?)
                .await?;
            serde_json::from_value::<lsp_types::CodeLens>(resolved)?
        } else {
            lens
        };
        // Resolving can await a language server. A newer request may have
        // invalidated the generation during that await; never execute it then.
        if !self
            .cached_code_lenses
            .lock()
            .await
            .matches(generation, uri)
        {
            bail!("code lenses changed while resolving; refresh code lenses");
        }
        if let Some(ref cmd) = lens.command {
            let result = self
                .request_with_timeout_inner(
                    None,
                    Some(ExecutionIdentity::CodeLens(generation, uri)),
                    "workspace/executeCommand",
                    json!({
                        "command": cmd.command,
                        "arguments": cmd.arguments,
                    }),
                    EXECUTE_COMMAND_TIMEOUT,
                )
                .await?
                .ok_or_else(|| anyhow::anyhow!("code lens execution was unexpectedly cancelled"))?;
            // Command may return a workspace edit
            if let Ok(edit) = serde_json::from_value::<lsp_types::WorkspaceEdit>(result) {
                return Ok(Some(types::from_lsp_workspace_edit(&edit)));
            }
        }
        Ok(None)
    }

    // ─── Type Hierarchy (LSP 3.17) ─────────────────────────

    pub async fn type_hierarchy_prepare(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Vec<lsp_types::TypeHierarchyItem>> {
        let result = self
            .request(
                "textDocument/prepareTypeHierarchy",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        Ok(serde_json::from_value(result)?)
    }

    pub async fn type_hierarchy_supertypes(
        &self,
        item: &lsp_types::TypeHierarchyItem,
    ) -> Result<Vec<types::CallHierarchyItem>> {
        let result = self
            .request(
                "typeHierarchy/supertypes",
                json!({
                    "item": item,
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        let items: Vec<lsp_types::TypeHierarchyItem> = serde_json::from_value(result)?;
        Ok(items
            .iter()
            .map(|i| types::CallHierarchyItem {
                name: i.name.clone(),
                kind: types::symbol_kind_label(i.kind).to_string(),
                uri: i.uri.to_string(),
                line: i.selection_range.start.line,
                character: i.selection_range.start.character,
                detail: i.detail.clone(),
                raw: None,
            })
            .collect())
    }

    pub async fn type_hierarchy_subtypes(
        &self,
        item: &lsp_types::TypeHierarchyItem,
    ) -> Result<Vec<types::CallHierarchyItem>> {
        let result = self
            .request(
                "typeHierarchy/subtypes",
                json!({
                    "item": item,
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        let items: Vec<lsp_types::TypeHierarchyItem> = serde_json::from_value(result)?;
        Ok(items
            .iter()
            .map(|i| types::CallHierarchyItem {
                name: i.name.clone(),
                kind: types::symbol_kind_label(i.kind).to_string(),
                uri: i.uri.to_string(),
                line: i.selection_range.start.line,
                character: i.selection_range.start.character,
                detail: i.detail.clone(),
                raw: None,
            })
            .collect())
    }

    // ─── Pull Diagnostics (LSP 3.17) ───────────────────────

    /// Request pull diagnostics. `Ok(None)` means the report carried no new
    /// information (an `unchanged` report) and existing diagnostics stand.
    pub async fn pull_diagnostics(&self, uri: &str) -> Result<Option<Vec<types::DiagnosticItem>>> {
        let result = self
            .request(
                "textDocument/diagnostic",
                json!({
                    "textDocument": { "uri": uri },
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(Some(vec![]));
        }
        // No previousResultId is ever sent, so servers should always answer
        // with a full DocumentDiagnosticReport; treat `unchanged` defensively
        // as "keep the current diagnostics" instead of clearing them.
        if result.get("kind").and_then(Value::as_str) == Some("unchanged") {
            return Ok(None);
        }
        let items_val = result.get("items").cloned().unwrap_or(Value::Array(vec![]));
        if let Ok(diags) = serde_json::from_value::<Vec<lsp_types::Diagnostic>>(items_val) {
            return Ok(Some(
                diags.into_iter().map(types::DiagnosticItem::from).collect(),
            ));
        }
        Ok(Some(vec![]))
    }

    pub async fn folding_range(&self, uri: &str) -> Result<Vec<types::FoldingRangeItem>> {
        let result = self
            .request(
                "textDocument/foldingRange",
                json!({
                    "textDocument": { "uri": uri },
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(vec![]);
        }
        let ranges: Vec<lsp_types::FoldingRange> = serde_json::from_value(result)?;
        Ok(ranges
            .iter()
            .map(|r| types::FoldingRangeItem {
                start_line: r.start_line,
                end_line: r.end_line,
                kind: r.kind.as_ref().map(|k| match k {
                    lsp_types::FoldingRangeKind::Comment => "comment".to_string(),
                    lsp_types::FoldingRangeKind::Imports => "imports".to_string(),
                    lsp_types::FoldingRangeKind::Region => "region".to_string(),
                }),
            })
            .collect())
    }

    pub async fn linked_editing_range(
        &self,
        uri: &str,
        line: u32,
        character: u32,
    ) -> Result<Option<types::LinkedEditingRangeItem>> {
        let result = self
            .request(
                "textDocument/linkedEditingRange",
                json!({
                    "textDocument": { "uri": uri },
                    "position": { "line": line, "character": character },
                }),
            )
            .await?;
        if result.is_null() {
            return Ok(None);
        }
        let ler: lsp_types::LinkedEditingRanges = serde_json::from_value(result)?;
        Ok(Some(types::LinkedEditingRangeItem {
            ranges: ler
                .ranges
                .iter()
                .map(|r| types::RangeItem {
                    line: r.start.line,
                    character: r.start.character,
                    end_line: r.end.line,
                    end_character: r.end.character,
                })
                .collect(),
            word_pattern: ler.word_pattern,
        }))
    }
}

/// Apply LSP semantic-token delta edits to the grouped representation used by
/// `lsp-types`. `start` and `deleteCount` are offsets into the wire-level flat
/// u32 array, where every semantic token occupies exactly five integers.
fn apply_semantic_token_edits(
    previous: &[lsp_types::SemanticToken],
    edits: &[lsp_types::SemanticTokensEdit],
) -> Result<Vec<lsp_types::SemanticToken>> {
    let mut edits = edits.to_vec();
    edits.sort_by_key(|edit| std::cmp::Reverse(edit.start));

    let mut upper_bound = previous.len();
    let mut normalized = Vec::with_capacity(edits.len());
    for edit in edits {
        if edit.start % 5 != 0 {
            bail!(
                "semantic-token edit start {} is not divisible by 5",
                edit.start
            );
        }
        if edit.delete_count % 5 != 0 {
            bail!(
                "semantic-token edit deleteCount {} is not divisible by 5",
                edit.delete_count
            );
        }

        let start = (edit.start / 5) as usize;
        let delete_count = (edit.delete_count / 5) as usize;
        let end = start
            .checked_add(delete_count)
            .ok_or_else(|| anyhow::anyhow!("semantic-token edit range overflow"))?;
        if start > previous.len() || end > previous.len() {
            bail!(
                "semantic-token edit range {start}..{end} exceeds {} cached tokens",
                previous.len()
            );
        }
        if end > upper_bound {
            bail!("semantic-token delta contains overlapping edits");
        }
        upper_bound = start;
        normalized.push((start, end, edit.data.unwrap_or_default()));
    }

    let mut data = previous.to_vec();
    for (start, end, replacement) in normalized {
        data.splice(start..end, replacement);
    }
    Ok(data)
}

#[cfg(test)]
mod semantic_token_delta_tests {
    use super::*;

    fn token(value: u32) -> lsp_types::SemanticToken {
        lsp_types::SemanticToken {
            delta_line: value,
            delta_start: value,
            length: 1,
            token_type: value,
            token_modifiers_bitset: 0,
        }
    }

    fn edit(
        start: u32,
        delete_count: u32,
        data: Option<Vec<lsp_types::SemanticToken>>,
    ) -> lsp_types::SemanticTokensEdit {
        lsp_types::SemanticTokensEdit {
            start,
            delete_count,
            data,
        }
    }

    #[test]
    fn applies_flat_wire_offsets_in_five_integer_token_units() {
        let previous = vec![token(1), token(2), token(3)];
        let edits = vec![edit(5, 5, Some(vec![token(9)]))];

        let updated = apply_semantic_token_edits(&previous, &edits).unwrap();

        assert_eq!(updated, vec![token(1), token(9), token(3)]);
    }

    #[test]
    fn supports_insertion_at_the_flat_array_end() {
        let previous = vec![token(1), token(2)];
        let edits = vec![edit(10, 0, Some(vec![token(3)]))];

        let updated = apply_semantic_token_edits(&previous, &edits).unwrap();

        assert_eq!(updated, vec![token(1), token(2), token(3)]);
    }

    #[test]
    fn rejects_out_of_bounds_edits_without_mutating_the_cache() {
        let previous = vec![token(1), token(2)];

        assert!(apply_semantic_token_edits(&previous, &[edit(15, 0, None)]).is_err());
        assert!(apply_semantic_token_edits(&previous, &[edit(5, 10, None)]).is_err());
        assert_eq!(previous, vec![token(1), token(2)]);
    }

    #[test]
    fn rejects_non_token_aligned_start_and_delete_count() {
        let previous = vec![token(1), token(2)];

        assert!(apply_semantic_token_edits(&previous, &[edit(1, 5, None)]).is_err());
        assert!(apply_semantic_token_edits(&previous, &[edit(5, 1, None)]).is_err());
    }
}

#[cfg(test)]
mod lifecycle_tests {
    use super::*;

    #[cfg(unix)]
    #[tokio::test]
    async fn eof_during_initialize_fails_without_waiting_for_request_timeout() {
        let args = vec!["-c".to_string(), "exit 0".to_string()];
        let result = tokio::time::timeout(
            Duration::from_secs(3),
            LspClient::start(
                "test-server",
                "sh",
                &args,
                "file:///tmp/",
                "/tmp",
                Some("/tmp"),
                None,
                None,
                Some(std::process::id()),
            ),
        )
        .await
        .expect("disconnect should wake initialize immediately");

        assert!(result.is_err());
    }
}

#[cfg(test)]
mod notification_tests {
    use super::*;

    #[tokio::test]
    async fn progress_string_tokens_are_forwarded_without_json_quotes() {
        let (tx, mut rx) = mpsc::channel(4);
        let msg = json!({
            "method": "$/progress",
            "params": {
                "token": "rustAnalyzer/Indexing",
                "value": { "kind": "begin", "title": "Indexing" }
            }
        });

        handle_server_notification("$/progress", &msg, &tx).await;

        match rx.recv().await.unwrap() {
            ServerEvent::Progress { token, kind, .. } => {
                assert_eq!(token, "rustAnalyzer/Indexing");
                assert_eq!(kind, "begin");
            }
            other => panic!("unexpected event: {other:?}"),
        }
    }

    #[tokio::test]
    async fn numeric_progress_tokens_survive_the_conversion() {
        let (tx, mut rx) = mpsc::channel(4);
        let msg = json!({
            "method": "$/progress",
            "params": { "token": 17, "value": { "kind": "end" } }
        });

        handle_server_notification("$/progress", &msg, &tx).await;

        match rx.recv().await.unwrap() {
            ServerEvent::Progress { token, .. } => assert_eq!(token, "17"),
            other => panic!("unexpected event: {other:?}"),
        }
    }
}

/// Parse GotoDefinitionResponse / locations.
fn parse_locations(result: Value) -> Result<Vec<types::Location>> {
    if result.is_null() {
        return Ok(vec![]);
    }
    // Single location
    if let Ok(loc) = serde_json::from_value::<lsp_types::Location>(result.clone()) {
        return Ok(vec![types::from_lsp_location(&loc)]);
    }
    // Array of locations
    if let Ok(locs) = serde_json::from_value::<Vec<lsp_types::Location>>(result.clone()) {
        return Ok(locs.iter().map(types::from_lsp_location).collect());
    }
    // Array of LocationLink
    if let Ok(links) = serde_json::from_value::<Vec<LocationLink>>(result) {
        return Ok(links
            .iter()
            .map(|l| types::Location {
                uri: types::decode_uri(&l.target_uri.to_string()),
                line: l.target_selection_range.start.line,
                character: l.target_selection_range.start.character,
                end_line: Some(l.target_selection_range.end.line),
                end_character: Some(l.target_selection_range.end.character),
            })
            .collect());
    }
    Ok(vec![])
}

fn select_document_link(
    links: &[DocumentLink],
    line: u32,
    character: u32,
) -> Option<types::Location> {
    links
        .iter()
        .filter_map(|link| {
            let target = link.target.as_ref()?.to_string();
            // Definition navigation opens an editor buffer; web links and
            // other URI schemes do not belong in this fallback.
            if !target.starts_with("file://") {
                return None;
            }

            let range = link.range;
            let contains_cursor = (line > range.start.line
                || (line == range.start.line && character >= range.start.character))
                && (line < range.end.line
                    || (line == range.end.line && character <= range.end.character));
            let is_on_line = line >= range.start.line && line <= range.end.line;
            if !is_on_line {
                return None;
            }

            let distance = if contains_cursor {
                0
            } else if line == range.start.line && character < range.start.character {
                range.start.character - character
            } else if line == range.end.line && character > range.end.character {
                character - range.end.character
            } else {
                0
            };

            Some((
                !contains_cursor,
                distance,
                types::Location {
                    uri: types::decode_uri(&target),
                    line: 0,
                    character: 0,
                    end_line: None,
                    end_character: None,
                },
            ))
        })
        .min_by_key(|(outside, distance, _)| (*outside, *distance))
        .map(|(_, _, location)| location)
}

#[cfg(test)]
mod document_link_tests {
    use super::*;

    fn link(start: u32, end: u32, target: &str) -> DocumentLink {
        DocumentLink {
            range: Range::new(Position::new(4, start), Position::new(4, end)),
            target: Some(target.parse().unwrap()),
            tooltip: None,
            data: None,
        }
    }

    #[test]
    fn selects_link_from_include_function_name_on_same_line() {
        let links = vec![link(8, 29, "file:///tmp/core/transformer.jl")];
        let location = select_document_link(&links, 4, 2).unwrap();
        assert_eq!(location.uri, "/tmp/core/transformer.jl");
        assert_eq!(location.line, 0);
    }

    #[test]
    fn prefers_link_containing_cursor_and_ignores_web_targets() {
        let links = vec![
            link(1, 5, "https://example.com"),
            link(10, 20, "file:///tmp/first.jl"),
            link(25, 35, "file:///tmp/second.jl"),
        ];
        let location = select_document_link(&links, 4, 28).unwrap();
        assert_eq!(location.uri, "/tmp/second.jl");
    }

    #[test]
    fn does_not_select_a_link_from_another_line() {
        let links = vec![link(8, 29, "file:///tmp/core/transformer.jl")];
        assert!(select_document_link(&links, 3, 8).is_none());
    }

    #[test]
    fn decodes_location_link_target_paths() {
        let result = json!([{
            "targetUri": "file:///tmp/My%20Project/source.jl",
            "targetRange": {
                "start": { "line": 1, "character": 0 },
                "end": { "line": 2, "character": 0 }
            },
            "targetSelectionRange": {
                "start": { "line": 1, "character": 4 },
                "end": { "line": 1, "character": 10 }
            }
        }]);
        let locations = parse_locations(result).unwrap();
        assert_eq!(locations[0].uri, "/tmp/My Project/source.jl");
    }
}

fn convert_doc_symbols(syms: &[lsp_types::DocumentSymbol]) -> Vec<types::DocumentSymbolItem> {
    syms.iter()
        .map(|s| types::DocumentSymbolItem {
            name: s.name.clone(),
            kind: types::symbol_kind_label(s.kind).to_string(),
            detail: s.detail.clone(),
            line: s.selection_range.start.line,
            character: s.selection_range.start.character,
            end_line: s.range.end.line,
            end_character: s.range.end.character,
            children: s
                .children
                .as_ref()
                .map(|c| convert_doc_symbols(c))
                .unwrap_or_default(),
        })
        .collect()
}

fn convert_call_hierarchy_item(item: lsp_types::CallHierarchyItem) -> types::CallHierarchyItem {
    types::CallHierarchyItem {
        name: item.name.clone(),
        kind: types::symbol_kind_label(item.kind).to_string(),
        uri: item.uri.to_string(),
        line: item.selection_range.start.line,
        character: item.selection_range.start.character,
        detail: item.detail.clone(),
        raw: Some(item),
    }
}

fn convert_selection_range(r: &lsp_types::SelectionRange) -> types::SelectionRangeItem {
    types::SelectionRangeItem {
        line: r.range.start.line,
        character: r.range.start.character,
        end_line: r.range.end.line,
        end_character: r.range.end.character,
        parent: r
            .parent
            .as_ref()
            .map(|p| Box::new(convert_selection_range(p))),
    }
}

/// Handle server-initiated requests (workspace/applyEdit, etc.)
#[allow(clippy::too_many_arguments)]
async fn handle_server_request(
    msg: &Value,
    transport: &Arc<Mutex<LspTransport>>,
    event_tx: &mpsc::Sender<ServerEvent>,
    settings: &Arc<RwLock<Value>>,
    dynamic_registrations: &Arc<Mutex<DynamicRegistrations>>,
    workspace_root: &Arc<(String, String)>,
    editor_ready: &Arc<AtomicBool>,
    local_filesystem: bool,
) {
    let method = msg.get("method").and_then(|m| m.as_str()).unwrap_or("");
    let id = msg.get("id").cloned().unwrap_or(Value::Null);

    match method {
        "workspace/applyEdit" if !editor_ready.load(Ordering::Acquire) => {
            // Sent while initialize is still in flight: the editor is not
            // draining events yet, so answer inline instead of deadlocking a
            // server that blocks its initialize response on the answer.
            let resp = json!({
                "jsonrpc": "2.0",
                "id": id,
                "result": {
                    "applied": false,
                    "failureReason": "editor is not ready during initialization",
                },
            });
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        "window/showMessageRequest" if !editor_ready.load(Ordering::Acquire) => {
            let resp = json!({ "jsonrpc": "2.0", "id": id, "result": Value::Null });
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        "workspace/applyEdit" => {
            // The response is deferred: the editor applies the edit and its
            // actual outcome travels back through `respond_to_server`. Only
            // edits that never reach the editor are answered here.
            let forward_result = match msg
                .get("params")
                .and_then(|params| params.get("edit"))
                .cloned()
                .ok_or_else(|| "workspace/applyEdit is missing params.edit".to_string())
                .and_then(|value| {
                    serde_json::from_value::<lsp_types::WorkspaceEdit>(value)
                        .map_err(|error| format!("invalid workspace edit: {error}"))
                }) {
                Ok(edit) => {
                    let ws_edit = types::from_lsp_workspace_edit(&edit);
                    event_tx
                        .send(ServerEvent::ApplyEdit {
                            id: id.clone(),
                            edit: ws_edit,
                        })
                        .await
                        .map_err(|_| "editor apply-edit channel is closed".to_string())
                }
                Err(error) => Err(error),
            };

            if let Err(reason) = forward_result {
                let resp = json!({
                    "jsonrpc": "2.0",
                    "id": id,
                    "result": { "applied": false, "failureReason": reason },
                });
                let mut t = transport.lock().await;
                let _ = t.send(&resp).await;
            }
        }
        "window/showMessageRequest" => {
            // Deferred like applyEdit: the editor's choice is returned through
            // `respond_to_server`. Losing the editor means answering null so
            // the server is never left waiting.
            let params = msg.get("params").cloned().unwrap_or(Value::Null);
            let level = match params.get("type").and_then(Value::as_u64) {
                Some(1) => "error",
                Some(2) => "warn",
                Some(3) => "info",
                _ => "debug",
            };
            let message = params
                .get("message")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let actions: Vec<String> = params
                .get("actions")
                .and_then(Value::as_array)
                .into_iter()
                .flatten()
                .filter_map(|action| action.get("title")?.as_str().map(str::to_owned))
                .collect();
            let forwarded = event_tx
                .send(ServerEvent::ShowMessageRequest {
                    id: id.clone(),
                    level: level.to_string(),
                    message,
                    actions,
                })
                .await;
            if forwarded.is_err() {
                let resp = json!({ "jsonrpc": "2.0", "id": id, "result": Value::Null });
                let mut t = transport.lock().await;
                let _ = t.send(&resp).await;
            }
        }
        "window/showDocument" => {
            let params = msg.get("params").cloned().unwrap_or(Value::Null);
            let uri = params
                .get("uri")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_string();
            let external = params
                .get("external")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let take_focus = params
                .get("takeFocus")
                .and_then(Value::as_bool)
                .unwrap_or(false);
            let selection = params
                .get("selection")
                .cloned()
                .and_then(|value| serde_json::from_value::<Range>(value).ok())
                .map(|range| types::RangeItem {
                    line: range.start.line,
                    character: range.start.character,
                    end_line: range.end.line,
                    end_character: range.end.character,
                });
            // The editor surfaces external URLs but never launches other
            // programs, so an external target was not actually "shown".
            let forwarded = !uri.is_empty()
                && event_tx
                    .send(ServerEvent::ShowDocument {
                        uri,
                        external,
                        take_focus,
                        selection,
                    })
                    .await
                    .is_ok();
            let success = forwarded && !external;
            let resp = json!({
                "jsonrpc": "2.0",
                "id": id,
                "result": { "success": success },
            });
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        "workspace/semanticTokens/refresh"
        | "workspace/inlayHint/refresh"
        | "workspace/codeLens/refresh"
        | "workspace/diagnostic/refresh" => {
            let what = match method {
                "workspace/semanticTokens/refresh" => "semanticTokens",
                "workspace/inlayHint/refresh" => "inlayHint",
                "workspace/codeLens/refresh" => "codeLens",
                _ => "diagnostics",
            };
            let _ = event_tx
                .send(ServerEvent::Refresh {
                    what: what.to_string(),
                })
                .await;
            let resp = json!({ "jsonrpc": "2.0", "id": id, "result": Value::Null });
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        "workspace/workspaceFolders" => {
            let (root_uri, root_path) = workspace_root.as_ref();
            let name = std::path::Path::new(root_path)
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("workspace");
            let resp = json!({
                "jsonrpc": "2.0",
                "id": id,
                "result": [{ "uri": root_uri, "name": name }],
            });
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        "workspace/configuration" => {
            let result = {
                let settings = settings.read().await;
                configuration_response(msg.get("params"), &settings)
            };
            let resp = json!({ "jsonrpc": "2.0", "id": id, "result": result });
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        "client/registerCapability" => {
            let root_uri = &workspace_root.0;
            let resp = match parse_server_registrations(
                msg.get("params").cloned(),
                root_uri.clone(),
                local_filesystem,
            )
            .await
            {
                Ok(registrations) => {
                    dynamic_registrations.lock().await.register(registrations);
                    json!({ "jsonrpc": "2.0", "id": id, "result": Value::Null })
                }
                Err(message) => json!({
                    "jsonrpc": "2.0",
                    "id": id,
                    "error": { "code": -32602, "message": message },
                }),
            };
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        "client/unregisterCapability" => {
            let params: std::result::Result<UnregistrationParams, _> =
                serde_json::from_value(msg.get("params").cloned().unwrap_or(Value::Null));
            let resp = match params {
                Ok(params) => {
                    dynamic_registrations
                        .lock()
                        .await
                        .unregister(&params.unregisterations);
                    json!({ "jsonrpc": "2.0", "id": id, "result": Value::Null })
                }
                Err(error) => json!({
                    "jsonrpc": "2.0",
                    "id": id,
                    "error": {
                        "code": -32602,
                        "message": format!("invalid capability unregistration: {error}"),
                    },
                }),
            };
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        "window/workDoneProgress/create" => {
            // Acknowledge with null result
            let resp = json!({ "jsonrpc": "2.0", "id": id, "result": Value::Null });
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
        _ => {
            eprintln!("[simplecc] unhandled server request: {method}");
            let resp = json!({
                "jsonrpc": "2.0",
                "id": id,
                "error": { "code": -32601, "message": "method not found" },
            });
            let mut t = transport.lock().await;
            let _ = t.send(&resp).await;
        }
    }
}

/// `OneOf<bool, Options>`: a server may answer a capability with a plain `true`
/// or with an options object, and `Some(Left(false))` is a real "no".
fn provides<T>(value: &Option<OneOf<bool, T>>) -> bool {
    matches!(value, Some(OneOf::Left(true)) | Some(OneOf::Right(_)))
}

#[cfg(test)]
mod workspace_edit_tests {
    use super::*;

    /// The rename-file refactor every server spells the same way: rewrite the
    /// importers, then move the file.  Both halves used to be dropped — the
    /// whole edit was answered `applied: false` the moment a resource
    /// operation appeared in it.
    #[test]
    fn keeps_resource_operations_in_wire_order() {
        let edit: lsp_types::WorkspaceEdit = serde_json::from_value(json!({
            "documentChanges": [
                {
                    "textDocument": {"uri": "file:///tmp/user.rs", "version": 1},
                    "edits": [{
                        "range": {
                            "start": {"line": 0, "character": 4},
                            "end": {"line": 0, "character": 7}
                        },
                        "newText": "new"
                    }]
                },
                {
                    "kind": "rename",
                    "oldUri": "file:///tmp/old.rs",
                    "newUri": "file:///tmp/new.rs",
                    "options": {"overwrite": true}
                },
                {"kind": "delete", "uri": "file:///tmp/gone.rs"}
            ]
        }))
        .unwrap();

        let converted = types::from_lsp_workspace_edit(&edit);
        let wire = serde_json::to_value(&converted).unwrap();
        let ops = wire["operations"].as_array().unwrap();

        assert_eq!(ops.len(), 3);
        assert_eq!(ops[0]["kind"], "edit");
        assert_eq!(ops[0]["uri"], "file:///tmp/user.rs");
        assert_eq!(ops[1]["kind"], "rename");
        assert_eq!(ops[1]["uri"], "file:///tmp/old.rs");
        assert_eq!(ops[1]["new_uri"], "file:///tmp/new.rs");
        assert_eq!(ops[1]["overwrite"], true);
        assert_eq!(ops[1]["ignore_if_exists"], false);
        assert_eq!(ops[2]["kind"], "delete");
        assert_eq!(ops[2]["recursive"], false);

        // The flat view an older Vim half reads still holds the text edits and
        // nothing else, so a version-skewed install degrades instead of failing.
        assert_eq!(wire["changes"].as_array().unwrap().len(), 1);
    }

    #[test]
    fn text_document_edits_appear_in_both_views() {
        let edit: lsp_types::WorkspaceEdit = serde_json::from_value(json!({
            "documentChanges": [{
                "textDocument": {"uri": "file:///tmp/main.rs", "version": 1},
                "edits": [{
                    "range": {
                        "start": {"line": 0, "character": 0},
                        "end": {"line": 0, "character": 0}
                    },
                    "newText": "fn main() {}"
                }]
            }]
        }))
        .unwrap();

        let converted = types::from_lsp_workspace_edit(&edit);
        assert_eq!(converted.changes.len(), 1);
        assert_eq!(converted.operations.len(), 1);
        assert_eq!(converted.changes[0].edits[0].new_text, "fn main() {}");
    }

    /// `create` carries no text; the file is created empty and a following
    /// edit fills it in.  Absent options mean the spec's defaults.
    #[test]
    fn create_defaults_to_neither_overwriting_nor_ignoring() {
        let edit: lsp_types::WorkspaceEdit = serde_json::from_value(json!({
            "documentChanges": [{"kind": "create", "uri": "file:///tmp/new.rs"}]
        }))
        .unwrap();

        let wire = serde_json::to_value(types::from_lsp_workspace_edit(&edit)).unwrap();
        let op = &wire["operations"][0];
        assert_eq!(op["kind"], "create");
        assert_eq!(op["overwrite"], false);
        assert_eq!(op["ignore_if_exists"], false);
        assert!(wire["changes"].as_array().unwrap().is_empty());
    }
}

fn configuration_response(params: Option<&Value>, settings: &Value) -> Vec<Value> {
    params
        .and_then(|params| params.get("items"))
        .and_then(Value::as_array)
        .map(|items| {
            items
                .iter()
                .map(|item| {
                    item.get("section")
                        .and_then(Value::as_str)
                        .map(|section| configuration_value(settings, section))
                        .unwrap_or_else(|| settings.clone())
                })
                .collect()
        })
        .unwrap_or_default()
}

#[cfg(all(test, unix))]
mod call_hierarchy_tests {
    use super::*;

    #[tokio::test]
    async fn each_direction_preserves_the_next_request_and_all_call_sites() {
        // The opaque token is different at every level. Feeding the first
        // item back for deeper requests must fail even though its URI matches.
        let server = r#"
import json, sys
def span(i):
    return dict(start=dict(line=i, character=4), end=dict(line=i, character=9))
def node(i):
    return dict(uri='file:///tmp/a.py', name='f'+str(i), kind=12, tags=[1],
                range=span(i), selectionRange=span(i), data=dict(token=[i, '中文']))
while True:
    headers = {}
    for line in sys.stdin.buffer:
        if line == b'\r\n':
            break
        key, value = line.split(b':', 1)
        headers[key.lower()] = value
    if not headers:
        break
    msg = json.loads(sys.stdin.buffer.read(int(headers[b'content-length'])))
    if 'id' not in msg:
        continue
    method = msg['method']
    if method == 'initialize':
        assert 'callHierarchy' in msg['params']['capabilities']['textDocument']
        result = dict(capabilities=dict(callHierarchyProvider={}))
    elif method == 'textDocument/prepareCallHierarchy':
        result = [node(0)]
    elif method == 'callHierarchy/incomingCalls':
        assert msg['params']['item'] == node(0)
        result = [{'from': node(1), 'fromRanges': [span(2), span(3)]}]
    elif method == 'callHierarchy/outgoingCalls':
        assert msg['params']['item'] == node(1)
        result = [dict(to=node(2), fromRanges=[span(4)])]
    else:
        result = None
    body = json.dumps(dict(jsonrpc='2.0', id=msg['id'], result=result)).encode()
    sys.stdout.buffer.write(b'Content-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
    sys.stdout.buffer.flush()
"#;
        let (client, _events) = LspClient::start(
            "call-hierarchy-test",
            "python3",
            &["-u".into(), "-c".into(), server.into()],
            "file:///tmp/",
            "/tmp",
            Some("/tmp"),
            None,
            None,
            Some(std::process::id()),
        )
        .await
        .unwrap();
        assert_eq!(client.editor_capabilities().await["call_hierarchy"], true);
        let root = client
            .call_hierarchy_prepare("file:///tmp/a.py", 0, 4)
            .await
            .unwrap();
        let callers = client
            .call_hierarchy_incoming(root[0].raw.as_ref().unwrap())
            .await
            .unwrap();
        let calls = json!(&callers);
        assert_eq!(calls[0]["item"]["kind"], "Function");
        assert_eq!(calls[0]["item"]["raw"]["tags"], json!([1]));
        assert_eq!(
            calls[0]["from_ranges"],
            json!([
                {"line": 2, "character": 4, "end_line": 2, "end_character": 9},
                {"line": 3, "character": 4, "end_line": 3, "end_character": 9}
            ])
        );
        let next = serde_json::from_value(calls[0]["item"]["raw"].clone()).unwrap();
        let callees = client.call_hierarchy_outgoing(&next).await.unwrap();
        assert_eq!(callees[0].from_ranges[0].line, 4);
        assert_eq!(
            json!(callees)[0]["item"]["raw"]["data"]["token"],
            json!([2, "中文"])
        );
        client.shutdown().await.unwrap();
    }
}

#[cfg(all(test, unix))]
mod watched_file_tests {
    use super::*;

    // Capture notifications through a real framed LSP transport. The request
    // after the batches is an ordering barrier, with no sleeps or OS watcher
    // timing involved in the assertions.
    async fn capture(kind: u32, batches: &[&[(&str, u32)]]) -> Value {
        let server = r#"
import json, sys
changes = []
def send(value):
    body = json.dumps(dict(jsonrpc='2.0', **value)).encode()
    sys.stdout.buffer.write(b'Content-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
    sys.stdout.buffer.flush()
while True:
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            sys.exit(0)
        if line in (b'\r\n', b'\n'):
            break
        key, value = line.decode().split(':', 1)
        headers[key.lower()] = value.strip()
    msg = json.loads(sys.stdin.buffer.read(int(headers['content-length'])))
    method = msg.get('method')
    if method == 'initialize':
        send(dict(id=msg['id'], result={'capabilities': {}}))
    elif method == 'workspace/didChangeWatchedFiles':
        changes.extend(msg['params']['changes'])
    elif method == 'test/changes':
        send(dict(id=msg['id'], result=changes))
    elif method == 'shutdown':
        send(dict(id=msg['id'], result=None))
    elif method == 'exit':
        break
"#;
        let (client, _events) = LspClient::start(
            "watched-files-test",
            "python3",
            &["-u".into(), "-c".into(), server.into()],
            "file:///tmp/",
            "/tmp",
            Some("/tmp"),
            None,
            None,
            Some(std::process::id()),
        )
        .await
        .unwrap();
        let registrations = json!({ "registrations": [{
            "id": "sources",
            "method": WATCHED_FILES_METHOD,
            "registerOptions": { "watchers": [{ "globPattern": "**/*.rs", "kind": kind }] }
        }] });
        client
            .dynamic_registrations
            .lock()
            .await
            .register(parse_registrations(Some(&registrations), "file:///tmp/").unwrap());
        for batch in batches {
            let changes: Vec<_> = batch
                .iter()
                .map(|(uri, kind)| (uri.to_string(), *kind))
                .collect();
            client.did_change_watched_files(&changes).await.unwrap();
        }
        let captured = client.request("test/changes", Value::Null).await.unwrap();
        client.shutdown().await.unwrap();
        captured
    }

    #[tokio::test]
    async fn repeated_create_delete_transitions_reach_the_server() {
        let uri = "file:///tmp/recreated.rs";
        let captured = capture(7, &[&[(uri, 1), (uri, 3), (uri, 1), (uri, 3)]]).await;
        assert_eq!(
            captured,
            json!([
                { "uri": uri, "type": 1 }, { "uri": uri, "type": 3 },
                { "uri": uri, "type": 1 }, { "uri": uri, "type": 3 }
            ])
        );
    }

    #[tokio::test]
    async fn lifecycle_transitions_survive_across_batches() {
        let uri = "file:///tmp/recreated.rs";
        let captured = capture(7, &[&[(uri, 1)], &[(uri, 3)], &[(uri, 1)], &[(uri, 3)]]).await;
        assert_eq!(
            captured,
            json!([
                { "uri": uri, "type": 1 }, { "uri": uri, "type": 3 },
                { "uri": uri, "type": 1 }, { "uri": uri, "type": 3 }
            ])
        );
    }

    #[tokio::test]
    async fn filtered_lifecycle_transition_invalidates_changed_deduplication() {
        let uri = "file:///tmp/recreated.rs";
        // This server watches changes only. The filtered delete/create must
        // still separate writes to two different incarnations of the file.
        let captured = capture(2, &[&[(uri, 2), (uri, 3), (uri, 1), (uri, 2)]]).await;
        assert_eq!(
            captured,
            json!([
                { "uri": uri, "type": 2 }, { "uri": uri, "type": 2 }
            ])
        );
    }

    #[tokio::test]
    async fn duplicate_changes_still_coalesce_per_uri_with_registration_filters() {
        let first = "file:///tmp/first.rs";
        let second = "file:///tmp/second.rs";
        let captured = capture(
            2,
            &[&[
                (first, 2),
                (first, 2),
                (second, 2),
                (second, 2),
                ("file:///tmp/unwatched.py", 2),
                ("file:///elsewhere/outside.rs", 2),
            ]],
        )
        .await;
        assert_eq!(
            captured,
            json!([
                { "uri": first, "type": 2 }, { "uri": second, "type": 2 }
            ])
        );
    }
}

fn configuration_value(settings: &Value, section: &str) -> Value {
    // Exact dotted keys allow compact overrides and take precedence over the
    // equivalent path in a nested settings object.
    if let Some(value) = settings.get(section) {
        return value.clone();
    }

    section
        .split('.')
        .try_fold(settings, |value, key| value.get(key))
        .cloned()
        .unwrap_or(Value::Null)
}

#[cfg(test)]
mod configuration_tests {
    use super::*;

    #[test]
    fn returns_configuration_items_in_request_order() {
        let settings = json!({
            "julia": {
                "lint": { "run": true },
                "completionmode": "qualify"
            }
        });
        let params = json!({
            "items": [
                { "section": "julia.completionmode" },
                { "section": "julia.lint.run" },
                { "section": "julia.unknown" }
            ]
        });
        assert_eq!(
            configuration_response(Some(&params), &settings),
            vec![json!("qualify"), json!(true), Value::Null]
        );
    }

    #[test]
    fn exact_dotted_setting_overrides_nested_value() {
        let settings = json!({
            "julia": { "lint": { "run": true } },
            "julia.lint.run": false
        });
        assert_eq!(
            configuration_value(&settings, "julia.lint.run"),
            json!(false)
        );
    }

    #[test]
    fn dynamic_watched_file_registrations_match_globs_bases_and_event_kinds() {
        let params = json!({
            "registrations": [
                {
                    "id": "sources",
                    "method": "workspace/didChangeWatchedFiles",
                    "registerOptions": {
                        "watchers": [{ "globPattern": "**/*.{rs,py}", "kind": 3 }]
                    }
                },
                {
                    "id": "config",
                    "method": "workspace/didChangeWatchedFiles",
                    "registerOptions": {
                        "watchers": [{
                            "globPattern": {
                                "baseUri": {
                                    "uri": "file:///workspace/config",
                                    "name": "config"
                                },
                                "pattern": "*.toml"
                            },
                            "kind": 4
                        }]
                    }
                }
            ]
        });
        let mut registrations = DynamicRegistrations::default();
        registrations.register(parse_registrations(Some(&params), "file:///workspace").unwrap());

        assert!(registrations.matches_watched_file("file:///workspace/src/main.rs", 1));
        assert!(registrations.matches_watched_file("file:///workspace/tools/check.py", 2));
        assert!(!registrations.matches_watched_file("file:///workspace/src/main.rs", 3));
        assert!(!registrations.matches_watched_file("file:///workspace/src/main.go", 1));
        assert!(!registrations.matches_watched_file("file:///workspace-other/main.rs", 1));
        assert!(registrations.matches_watched_file("file:///workspace/config/rustfmt.toml", 3));
        assert!(
            !registrations.matches_watched_file("file:///workspace/config/nested/rustfmt.toml", 3)
        );
        assert!(!registrations.matches_watched_file("file:///workspace/config/rustfmt.toml", 2));
    }

    #[tokio::test]
    async fn stalled_base_resolution_keeps_lexical_registration_and_bounded_workers() {
        let params = json!({"registrations": [{
            "id": "files", "method": WATCHED_FILES_METHOD,
            "registerOptions": {"watchers": [{"globPattern": "*.rs"}]}
        }]});
        let registrations = parse_registrations(Some(&params), "file:///workspace/").unwrap();
        let slots = Arc::new(tokio::sync::Semaphore::new(1));
        let (started, entered) = tokio::sync::oneshot::channel();
        let (release, blocked) = std::sync::mpsc::channel();
        let task = tokio::spawn(try_resolve_registration_bases(
            registrations.clone(),
            slots.clone(),
            Duration::from_millis(20),
            move |mut candidate| {
                started.send(()).unwrap();
                blocked.recv().unwrap();
                candidate[0].1.watched_files.as_mut().unwrap()[0].canonical_base_uri =
                    Some(url::Url::parse("file:///late/").unwrap());
                candidate
            },
        ));
        tokio::time::timeout(Duration::from_secs(2), entered)
            .await
            .unwrap()
            .unwrap();
        let fallback = tokio::time::timeout(Duration::from_secs(1), task)
            .await
            .unwrap()
            .unwrap();
        let pattern = &fallback[0].1.watched_files.as_ref().unwrap()[0];
        assert!(pattern.canonical_base_uri.is_none());
        assert!(pattern.matches("file:///workspace/file.rs", 3));
        assert_eq!(
            slots.available_permits(),
            0,
            "timed-out syscall still owns its worker slot"
        );
        let ran = Arc::new(AtomicBool::new(false));
        let observed = ran.clone();
        let second = try_resolve_registration_bases(
            registrations,
            slots.clone(),
            Duration::from_secs(1),
            move |candidate| {
                observed.store(true, Ordering::Release);
                candidate
            },
        )
        .await;
        assert!(
            !ran.load(Ordering::Acquire),
            "no worker may start while the slots are occupied"
        );
        assert!(
            second[0].1.watched_files.as_ref().unwrap()[0]
                .canonical_base_uri
                .is_none()
        );
        release.send(()).unwrap();
        tokio::time::timeout(Duration::from_secs(2), async {
            while slots.available_permits() == 0 {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        assert!(
            pattern.canonical_base_uri.is_none(),
            "late completion cannot mutate the installed fallback"
        );
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn local_watched_aliases_keep_delete_matching_and_remote_isolation() {
        let root = std::env::temp_dir().join(format!(
            "simplecc-base #别名-{}-{}",
            std::process::id(),
            std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        std::fs::create_dir(&root).unwrap();
        let root = std::fs::canonicalize(root).unwrap();
        let first = root.join("first");
        let second = root.join("second");
        let alias = root.join("alias");
        std::fs::create_dir(&first).unwrap();
        std::fs::create_dir(&second).unwrap();
        std::os::unix::fs::symlink(&first, &alias).unwrap();
        let uri = |path: &std::path::Path| url::Url::from_file_path(path).unwrap().to_string();
        let alias_uri = uri(&alias);
        let first_deleted = uri(&first.join("already-deleted.rs"));
        let second_deleted = uri(&second.join("already-deleted.rs"));
        let lexical_deleted = uri(&alias.join("already-deleted.rs"));
        let params = |base| {
            json!({"registrations": [{
                "id": "alias", "method": WATCHED_FILES_METHOD,
                "registerOptions": {"watchers": [{
                    "globPattern": {"baseUri": base, "pattern": "*.rs"}, "kind": 4
                }]}
            }]})
        };
        // Both RelativePattern baseUri shapes must preserve the same behavior.
        for base in [json!(alias_uri), json!({"uri": alias_uri, "name": "alias"})] {
            let local = parse_server_registrations(Some(params(base.clone())), uri(&root), true)
                .await
                .unwrap();
            let pattern = &local[0].1.watched_files.as_ref().unwrap()[0];
            assert!(pattern.matches(&first_deleted, 3));
            assert!(pattern.matches(&lexical_deleted, 3));
            assert!(
                !pattern.matches(&first_deleted, 1),
                "keep event-kind filtering"
            );
            assert!(
                !pattern.matches(&uri(&first.join("nested/file.rs")), 3),
                "keep glob depth"
            );
            assert!(
                !pattern.matches(&uri(&root.join("first-other/file.rs")), 3),
                "keep directory boundaries"
            );
            assert!(
                !pattern.matches(&uri(&first.join("file.py")), 3),
                "keep extension filtering"
            );
            let remote = parse_server_registrations(Some(params(base)), uri(&root), false)
                .await
                .unwrap();
            let remote_pattern = &remote[0].1.watched_files.as_ref().unwrap()[0];
            assert!(remote_pattern.canonical_base_uri.is_none());
            assert!(
                !remote_pattern.matches(&first_deleted, 3),
                "remote URIs must not resolve through a coincident local symlink"
            );
            assert!(remote_pattern.matches(&lexical_deleted, 3));
        }
        let registered =
            parse_server_registrations(Some(params(json!(alias_uri))), uri(&root), true)
                .await
                .unwrap();
        let old = &registered[0].1.watched_files.as_ref().unwrap()[0];
        std::fs::remove_file(&alias).unwrap();
        std::os::unix::fs::symlink(&second, &alias).unwrap();
        assert!(
            old.matches(&first_deleted, 3),
            "existing registration pins its resolved base"
        );
        assert!(!old.matches(&second_deleted, 3));
        let replaced = parse_server_registrations(Some(params(json!(alias_uri))), uri(&root), true)
            .await
            .unwrap();
        let new = &replaced[0].1.watched_files.as_ref().unwrap()[0];
        assert!(new.matches(&second_deleted, 3));
        assert!(!new.matches(&first_deleted, 3));
        std::fs::remove_dir(&first).unwrap();
        assert!(
            old.matches(&first_deleted, 3),
            "deletion must still match after even the base directory is gone"
        );
        std::fs::remove_file(&alias).unwrap();
        let missing = parse_server_registrations(Some(params(json!(alias_uri))), uri(&root), true)
            .await
            .unwrap();
        let missing = &missing[0].1.watched_files.as_ref().unwrap()[0];
        assert!(missing.canonical_base_uri.is_none());
        assert!(
            missing.matches(&lexical_deleted, 3),
            "unresolvable local bases retain lexical semantics"
        );
        std::fs::remove_dir_all(root).unwrap();
    }

    #[test]
    fn dynamic_registration_ids_can_be_replaced_and_unregistered() {
        let rust = json!({
            "registrations": [{
                "id": "sources",
                "method": "workspace/didChangeWatchedFiles",
                "registerOptions": { "watchers": [{ "globPattern": "**/*.rs" }] }
            }]
        });
        let python = json!({
            "registrations": [{
                "id": "sources",
                "method": "workspace/didChangeWatchedFiles",
                "registerOptions": { "watchers": [{ "globPattern": "**/*.py" }] }
            }]
        });
        let mut registrations = DynamicRegistrations::default();
        registrations.register(parse_registrations(Some(&rust), "file:///workspace").unwrap());
        assert!(registrations.matches_watched_file("file:///workspace/src/main.rs", 2));

        registrations.register(parse_registrations(Some(&python), "file:///workspace").unwrap());
        assert!(!registrations.matches_watched_file("file:///workspace/src/main.rs", 2));
        assert!(registrations.matches_watched_file("file:///workspace/src/main.py", 2));

        registrations.unregister(&[Unregistration {
            id: "sources".to_string(),
            method: "workspace/didChangeConfiguration".to_string(),
        }]);
        assert!(registrations.matches_watched_file("file:///workspace/src/main.py", 2));

        registrations.unregister(&[Unregistration {
            id: "sources".to_string(),
            method: WATCHED_FILES_METHOD.to_string(),
        }]);
        assert!(!registrations.matches_watched_file("file:///workspace/src/main.py", 2));
    }

    #[test]
    fn rejects_invalid_dynamic_watched_file_options() {
        let missing_options = json!({
            "registrations": [{
                "id": "files",
                "method": "workspace/didChangeWatchedFiles"
            }]
        });
        assert!(parse_registrations(Some(&missing_options), "file:///workspace").is_err());

        let bad_glob = json!({
            "registrations": [{
                "id": "files",
                "method": "workspace/didChangeWatchedFiles",
                "registerOptions": { "watchers": [{ "globPattern": "[" }] }
            }]
        });
        assert!(parse_registrations(Some(&bad_glob), "file:///workspace").is_err());
    }

    #[test]
    fn advertises_dynamic_configuration_updates() {
        let capabilities = client_capabilities();
        assert_eq!(
            capabilities
                .workspace
                .and_then(|workspace| workspace.did_change_configuration)
                .and_then(|configuration| configuration.dynamic_registration),
            Some(true)
        );
    }
}

/// Handle server notifications (diagnostics, log, etc.)
async fn handle_server_notification(
    method: &str,
    msg: &Value,
    event_tx: &mpsc::Sender<ServerEvent>,
) {
    let params = msg.get("params").cloned().unwrap_or(Value::Null);
    match method {
        "textDocument/publishDiagnostics" => {
            if let Ok(pd) = serde_json::from_value::<PublishDiagnosticsParams>(params) {
                let items: Vec<types::DiagnosticItem> = pd
                    .diagnostics
                    .into_iter()
                    .map(types::DiagnosticItem::from)
                    .collect();
                let _ = event_tx
                    .send(ServerEvent::Diagnostics {
                        // Decode exactly as `Location` already does. The `url`
                        // crate's PATH encode-set leaves @ ( ) + , ; = & ' ! $ *
                        // alone while Vim's own encoder escapes them, so a raw
                        // URI string is not a key the editor can look up.
                        uri: types::decode_uri(&pd.uri.to_string()),
                        diagnostics: items,
                    })
                    .await;
            }
        }
        "window/logMessage" | "window/showMessage" => {
            let level = match params.get("type").and_then(|t| t.as_u64()) {
                Some(1) => "error",
                Some(2) => "warn",
                Some(3) => "info",
                _ => "debug",
            };
            let message = params
                .get("message")
                .and_then(|m| m.as_str())
                .unwrap_or("")
                .to_string();
            let event = if method == "window/logMessage" {
                ServerEvent::LogMessage {
                    level: level.to_string(),
                    message,
                }
            } else {
                ServerEvent::ShowMessage {
                    level: level.to_string(),
                    message,
                }
            };
            let _ = event_tx.send(event).await;
        }
        "$/progress" => {
            // Forward progress to Vim
            if let Some(token) = params.get("token")
                && let Some(value) = params.get("value")
            {
                let kind = value.get("kind").and_then(|k| k.as_str()).unwrap_or("");
                let title = value.get("title").and_then(|t| t.as_str()).unwrap_or("");
                let message = value.get("message").and_then(|m| m.as_str()).unwrap_or("");
                let percentage = value.get("percentage").and_then(|p| p.as_u64());
                // String tokens must not gain JSON quotes, or begin/end
                // events for the same token stop correlating in the UI.
                let token = match token {
                    Value::String(s) => s.clone(),
                    other => other.to_string(),
                };
                let _ = event_tx
                    .send(ServerEvent::Progress {
                        token,
                        kind: kind.to_string(),
                        title: title.to_string(),
                        message: message.to_string(),
                        percentage,
                    })
                    .await;
            }
        }
        "window/workDoneProgress" => {}
        _ => {
            // Ignore unknown notifications
        }
    }
}

/// Build client capabilities to advertise to server.
fn client_capabilities() -> ClientCapabilities {
    ClientCapabilities {
        text_document: Some(TextDocumentClientCapabilities {
            completion: Some(CompletionClientCapabilities {
                completion_item: Some(CompletionItemCapability {
                    snippet_support: Some(true),
                    documentation_format: Some(vec![MarkupKind::PlainText, MarkupKind::Markdown]),
                    resolve_support: Some(CompletionItemCapabilityResolveSupport {
                        properties: vec!["documentation".to_string(), "detail".to_string()],
                    }),
                    ..Default::default()
                }),
                ..Default::default()
            }),
            hover: Some(HoverClientCapabilities {
                content_format: Some(vec![MarkupKind::Markdown, MarkupKind::PlainText]),
                ..Default::default()
            }),
            definition: Some(GotoCapability {
                link_support: Some(true),
                ..Default::default()
            }),
            document_link: Some(DocumentLinkClientCapabilities {
                dynamic_registration: Some(false),
                tooltip_support: Some(true),
            }),
            references: Some(DynamicRegistrationClientCapabilities {
                dynamic_registration: Some(false),
            }),
            signature_help: Some(SignatureHelpClientCapabilities {
                signature_information: Some(SignatureInformationSettings {
                    documentation_format: Some(vec![MarkupKind::Markdown, MarkupKind::PlainText]),
                    parameter_information: Some(ParameterInformationSettings {
                        label_offset_support: Some(true),
                    }),
                    ..Default::default()
                }),
                ..Default::default()
            }),
            code_action: Some(CodeActionClientCapabilities {
                code_action_literal_support: Some(CodeActionLiteralSupport {
                    code_action_kind: CodeActionKindLiteralSupport {
                        value_set: vec![
                            "quickfix".to_string(),
                            "refactor".to_string(),
                            "refactor.extract".to_string(),
                            "refactor.inline".to_string(),
                            "refactor.rewrite".to_string(),
                            "source".to_string(),
                            "source.organizeImports".to_string(),
                        ],
                    },
                }),
                data_support: Some(true),
                resolve_support: Some(CodeActionCapabilityResolveSupport {
                    properties: vec!["edit".to_string(), "command".to_string()],
                }),
                ..Default::default()
            }),
            formatting: Some(DynamicRegistrationClientCapabilities {
                dynamic_registration: Some(false),
            }),
            rename: Some(RenameClientCapabilities {
                prepare_support: Some(true),
                ..Default::default()
            }),
            publish_diagnostics: Some(PublishDiagnosticsClientCapabilities {
                related_information: Some(true),
                data_support: Some(true),
                ..Default::default()
            }),
            synchronization: Some(TextDocumentSyncClientCapabilities {
                did_save: Some(true),
                ..Default::default()
            }),
            implementation: Some(GotoCapability {
                link_support: Some(true),
                ..Default::default()
            }),
            type_definition: Some(GotoCapability {
                link_support: Some(true),
                ..Default::default()
            }),
            document_symbol: Some(DocumentSymbolClientCapabilities {
                hierarchical_document_symbol_support: Some(true),
                ..Default::default()
            }),
            document_highlight: Some(DocumentHighlightClientCapabilities {
                ..Default::default()
            }),
            inlay_hint: Some(InlayHintClientCapabilities {
                ..Default::default()
            }),
            call_hierarchy: Some(CallHierarchyClientCapabilities {
                ..Default::default()
            }),
            type_hierarchy: Some(TypeHierarchyClientCapabilities {
                ..Default::default()
            }),
            selection_range: Some(SelectionRangeClientCapabilities {
                ..Default::default()
            }),
            semantic_tokens: Some(SemanticTokensClientCapabilities {
                requests: SemanticTokensClientCapabilitiesRequests {
                    full: Some(SemanticTokensFullOptions::Delta { delta: Some(true) }),
                    range: Some(true),
                },
                token_types: vec![
                    SemanticTokenType::NAMESPACE,
                    SemanticTokenType::TYPE,
                    SemanticTokenType::CLASS,
                    SemanticTokenType::ENUM,
                    SemanticTokenType::INTERFACE,
                    SemanticTokenType::STRUCT,
                    SemanticTokenType::TYPE_PARAMETER,
                    SemanticTokenType::PARAMETER,
                    SemanticTokenType::VARIABLE,
                    SemanticTokenType::PROPERTY,
                    SemanticTokenType::ENUM_MEMBER,
                    SemanticTokenType::EVENT,
                    SemanticTokenType::FUNCTION,
                    SemanticTokenType::METHOD,
                    SemanticTokenType::MACRO,
                    SemanticTokenType::KEYWORD,
                    SemanticTokenType::MODIFIER,
                    SemanticTokenType::COMMENT,
                    SemanticTokenType::STRING,
                    SemanticTokenType::NUMBER,
                    SemanticTokenType::REGEXP,
                    SemanticTokenType::OPERATOR,
                    SemanticTokenType::DECORATOR,
                ],
                token_modifiers: vec![
                    SemanticTokenModifier::DECLARATION,
                    SemanticTokenModifier::DEFINITION,
                    SemanticTokenModifier::READONLY,
                    SemanticTokenModifier::STATIC,
                    SemanticTokenModifier::DEPRECATED,
                    SemanticTokenModifier::ABSTRACT,
                    SemanticTokenModifier::ASYNC,
                    SemanticTokenModifier::MODIFICATION,
                    SemanticTokenModifier::DOCUMENTATION,
                    SemanticTokenModifier::DEFAULT_LIBRARY,
                ],
                formats: vec![lsp_types::TokenFormat::RELATIVE],
                ..Default::default()
            }),
            folding_range: Some(FoldingRangeClientCapabilities {
                ..Default::default()
            }),
            linked_editing_range: Some(LinkedEditingRangeClientCapabilities {
                ..Default::default()
            }),
            ..Default::default()
        }),
        window: Some(WindowClientCapabilities {
            work_done_progress: Some(true),
            show_message: Some(ShowMessageRequestClientCapabilities {
                message_action_item: Some(MessageActionItemCapabilities {
                    additional_properties_support: Some(false),
                }),
            }),
            show_document: Some(ShowDocumentClientCapabilities { support: true }),
        }),
        workspace: Some(WorkspaceClientCapabilities {
            file_operations: Some(lsp_types::WorkspaceFileOperationsClientCapabilities {
                dynamic_registration: Some(false),
                will_rename: Some(true),
                did_rename: Some(true),
                ..Default::default()
            }),
            apply_edit: Some(true),
            workspace_edit: Some(WorkspaceEditClientCapabilities {
                document_changes: Some(true),
                // Without this list a server must assume the client can only
                // rewrite files that already exist, so rust-analyzer's "move to
                // submodule", tsserver's "move to a new file" and every
                // rename-file refactor are never offered in the first place.
                resource_operations: Some(vec![
                    ResourceOperationKind::Create,
                    ResourceOperationKind::Rename,
                    ResourceOperationKind::Delete,
                ]),
                // A half-applied refactor is worse than none, and the editor
                // half stops at the first failing operation: ask the server to
                // treat failure as "the whole edit was rejected".
                failure_handling: Some(FailureHandlingKind::Abort),
                ..Default::default()
            }),
            workspace_folders: Some(true),
            configuration: Some(true),
            did_change_configuration: Some(DynamicRegistrationClientCapabilities {
                dynamic_registration: Some(true),
            }),
            did_change_watched_files: Some(DidChangeWatchedFilesClientCapabilities {
                dynamic_registration: Some(true),
                relative_pattern_support: Some(true),
            }),
            symbol: Some(WorkspaceSymbolClientCapabilities {
                ..Default::default()
            }),
            semantic_tokens: Some(SemanticTokensWorkspaceClientCapabilities {
                refresh_support: Some(true),
            }),
            inlay_hint: Some(InlayHintWorkspaceClientCapabilities {
                refresh_support: Some(true),
            }),
            code_lens: Some(CodeLensWorkspaceClientCapabilities {
                refresh_support: Some(true),
            }),
            diagnostic: Some(DiagnosticWorkspaceClientCapabilities {
                refresh_support: Some(true),
            }),
            ..Default::default()
        }),
        general: Some(GeneralClientCapabilities {
            // Positions cross the daemon verbatim and Vim converts to UTF-16;
            // pinning the encoding stops servers from assuming anything else.
            position_encodings: Some(vec![PositionEncodingKind::UTF16]),
            ..Default::default()
        }),
        ..Default::default()
    }
}

#[cfg(test)]
mod code_lens_cache_tests {
    use super::*;

    fn lens(title: &str) -> lsp_types::CodeLens {
        lsp_types::CodeLens {
            range: Range::new(Position::new(0, 0), Position::new(0, 1)),
            command: Some(Command::new(title.to_owned(), "test.run".to_owned(), None)),
            data: None,
        }
    }

    #[test]
    fn code_lens_identity_rejects_another_document_or_generation() {
        let mut cache = CodeLensCache::default();
        assert!(cache.begin(10, "file:///first.rs"));
        assert!(cache.replace(10, "file:///first.rs", vec![lens("First")]));
        assert_eq!(
            cache
                .lens(10, "file:///first.rs", 0)
                .unwrap()
                .command
                .unwrap()
                .title,
            "First"
        );
        assert!(cache.lens(10, "file:///second.rs", 0).is_err());
        assert!(cache.lens(9, "file:///first.rs", 0).is_err());
        assert!(cache.lens(10, "file:///first.rs", 1).is_err());
    }

    #[test]
    fn new_request_retires_old_indices_before_the_reply_arrives() {
        let mut cache = CodeLensCache::default();
        assert!(cache.begin(10, "file:///first.rs"));
        assert!(cache.replace(10, "file:///first.rs", vec![lens("First")]));
        assert!(cache.begin(11, "file:///second.rs"));
        assert!(cache.lens(10, "file:///first.rs", 0).is_err());
        assert!(cache.lens(11, "file:///second.rs", 0).is_err());
        assert!(!cache.begin(9, "file:///first.rs"));
        assert!(!cache.replace(10, "file:///first.rs", vec![lens("Late")]));
        assert!(cache.replace(11, "file:///second.rs", vec![lens("Second")]));
        assert_eq!(
            cache
                .lens(11, "file:///second.rs", 0)
                .unwrap()
                .command
                .unwrap()
                .title,
            "Second"
        );
    }

    #[test]
    fn empty_reply_clears_the_executable_snapshot() {
        let mut cache = CodeLensCache::default();
        assert!(cache.begin(10, "file:///first.rs"));
        assert!(cache.replace(10, "file:///first.rs", vec![lens("First")]));
        assert!(cache.begin(11, "file:///first.rs"));
        assert!(cache.replace(11, "file:///first.rs", vec![]));
        assert!(cache.lens(10, "file:///first.rs", 0).is_err());
        assert!(cache.lens(11, "file:///first.rs", 0).is_err());
    }

    #[test]
    fn document_invalidation_preserves_watermark_and_rejects_late_repopulation() {
        let mut cache = CodeLensCache::default();
        assert!(cache.begin(10, "file:///first.rs"));
        assert!(cache.replace(10, "file:///first.rs", vec![lens("First")]));
        cache.invalidate_uri("file:///other.rs");
        assert!(cache.lens(10, "file:///first.rs", 0).is_ok());
        cache.invalidate_uri("file:///first.rs");
        assert_eq!(cache.generation, 10);
        assert!(!cache.matches(10, "file:///first.rs"));
        assert!(!cache.matches(10, ""));
        assert!(!cache.replace(10, "file:///first.rs", vec![lens("Late")]));
        assert!(!cache.begin(10, "file:///first.rs"));
        assert!(!cache.begin(9, "file:///other.rs"));
        assert!(cache.begin(11, "file:///first.rs"));
        assert!(cache.replace(11, "file:///first.rs", vec![lens("Fresh")]));
        cache.invalidate();
        assert!(!cache.replace(11, "file:///first.rs", vec![lens("After refresh")]));
        assert!(cache.begin(12, "file:///first.rs"));
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn document_changes_and_server_refresh_cancel_a_resolving_lens() {
        // A controlled real LSP transport leaves resolve pending until the
        // test releases it. No timer race decides whether an edit wins.
        let server = r#"
import json, sys
pending = None
executions = 0
def send(value):
    body = json.dumps(dict(jsonrpc='2.0', **value)).encode()
    sys.stdout.buffer.write(b'Content-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
    sys.stdout.buffer.flush()
while True:
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            sys.exit(0)
        if line in (b'\r\n', b'\n'):
            break
        key, value = line.decode().split(':', 1)
        headers[key.lower()] = value.strip()
    msg = json.loads(sys.stdin.buffer.read(int(headers['content-length'])))
    method = msg.get('method')
    if method == 'initialize':
        send(dict(id=msg['id'], result={'capabilities': {'codeLensProvider': {'resolveProvider': True}}}))
    elif method == 'codeLens/resolve':
        pending = msg
        send(dict(method='window/logMessage', params={'type': 3, 'message': 'resolving'}))
    elif method == 'test/release':
        result = pending['params']
        result['command'] = {'title': 'Run', 'command': 'test.run'}
        send(dict(id=pending['id'], result=result))
        pending = None
    elif method == 'test/refresh':
        send(dict(id='refresh', method='workspace/codeLens/refresh'))
    elif method == 'workspace/executeCommand':
        executions += 1
        send(dict(id=msg['id'], result=None))
    elif method == 'test/executions':
        send(dict(id=msg['id'], result=executions))
    elif method == 'shutdown':
        send(dict(id=msg['id'], result=None))
    elif method == 'exit':
        break
"#;
        let (client, mut events) = LspClient::start(
            "code-lens-test",
            "python3",
            &["-u".into(), "-c".into(), server.into()],
            "file:///tmp/",
            "/tmp",
            Some("/tmp"),
            None,
            None,
            Some(std::process::id()),
        )
        .await
        .unwrap();
        let uri = "file:///tmp/first.rs";
        for (index, lifecycle) in ["open", "change", "close", "refresh"].iter().enumerate() {
            let generation = index as u64 + 1;
            {
                let mut cache = client.cached_code_lenses.lock().await;
                assert!(cache.begin(generation, uri));
                let mut unresolved = lens("Run");
                unresolved.command = None;
                assert!(cache.replace(generation, uri, vec![unresolved]));
            }
            client
                .did_change("file:///tmp/other.rs", 2, Some("unrelated"), None)
                .await
                .unwrap();
            let executing = client.clone();
            let task =
                tokio::spawn(async move { executing.execute_code_lens(generation, uri, 0).await });
            let event = tokio::time::timeout(Duration::from_secs(5), events.recv())
                .await
                .unwrap()
                .unwrap();
            assert!(
                matches!(event, ServerEvent::LogMessage { message, .. } if message == "resolving")
            );
            match *lifecycle {
                "open" => client.did_open(uri, "rust", 2, "new").await.unwrap(),
                "change" => client.did_change(uri, 2, Some("new"), None).await.unwrap(),
                "close" => client.did_close(uri).await.unwrap(),
                _ => {
                    client.notify("test/refresh", Value::Null).await.unwrap();
                    let event = tokio::time::timeout(Duration::from_secs(5), events.recv())
                        .await
                        .unwrap()
                        .unwrap();
                    assert!(matches!(event, ServerEvent::Refresh { what } if what == "codeLens"));
                }
            }
            client.notify("test/release", Value::Null).await.unwrap();
            let result = tokio::time::timeout(Duration::from_secs(5), task)
                .await
                .unwrap()
                .unwrap();
            assert!(
                result
                    .unwrap_err()
                    .to_string()
                    .contains("changed while resolving")
            );
            assert_eq!(
                client
                    .request("test/executions", Value::Null)
                    .await
                    .unwrap(),
                json!(0)
            );
            let mut cache = client.cached_code_lenses.lock().await;
            assert!(!cache.replace(generation, uri, vec![lens("Late")]));
            assert!(!cache.begin(generation, uri));
        }
        client.shutdown().await.unwrap();
    }
    #[cfg(unix)]
    #[tokio::test]
    async fn code_lens_identity_is_checked_at_send_and_unlocked_before_reply() {
        let server = r#"
import json, sys
pending = None
executions = 0
def send(value):
    body = json.dumps(dict(jsonrpc='2.0', **value)).encode()
    sys.stdout.buffer.write(b'Content-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
    sys.stdout.buffer.flush()
while True:
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            sys.exit(0)
        if line in (b'\r\n', b'\n'):
            break
        key, value = line.decode().split(':', 1)
        headers[key.lower()] = value.strip()
    msg = json.loads(sys.stdin.buffer.read(int(headers['content-length'])))
    method = msg.get('method')
    if method == 'initialize':
        send(dict(id=msg['id'], result={'capabilities': {'codeLensProvider': {'resolveProvider': True}}}))
    elif method == 'textDocument/codeLens':
        send(dict(id=msg['id'], result=[]))
    elif method == 'workspace/executeCommand':
        executions += 1
        pending = msg
        send(dict(method='window/logMessage', params={'type': 3, 'message': 'executing'}))
    elif method == 'test/release':
        send(dict(id=pending['id'], result=None))
        pending = None
    elif method == 'test/executions':
        send(dict(id=msg['id'], result=executions))
    elif method == 'shutdown':
        send(dict(id=msg['id'], result=None))
    elif method == 'exit':
        break
"#;
        let (client, mut events) = LspClient::start(
            "code-lens-send-test",
            "python3",
            &["-u".into(), "-c".into(), server.into()],
            "file:///tmp/",
            "/tmp",
            Some("/tmp"),
            None,
            None,
            Some(std::process::id()),
        )
        .await
        .unwrap();
        let uri = "file:///tmp/first.rs";
        for (generation, lifecycle) in [(10, "change"), (20, "request")] {
            {
                let mut cache = client.cached_code_lenses.lock().await;
                assert!(cache.begin(generation, uri));
                assert!(cache.replace(generation, uri, vec![lens("Run")]));
            }
            // Hold the transport until execution has passed its early check
            // and registered a pending response. This fixes the race order
            // without sleeps or production-only test hooks.
            let transport = client.transport.lock().await;
            let executing = client.clone();
            let execution =
                tokio::spawn(async move { executing.execute_code_lens(generation, uri, 0).await });
            tokio::time::timeout(Duration::from_secs(5), async {
                while client.pending.lock().await.is_empty() {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            let invalidating = client.clone();
            let invalidation = tokio::spawn(async move {
                if lifecycle == "change" {
                    invalidating
                        .did_change(uri, 2, Some("edited"), None)
                        .await
                        .unwrap();
                } else {
                    assert!(
                        invalidating
                            .code_lens(generation + 1, uri)
                            .await
                            .unwrap()
                            .is_some()
                    );
                }
            });
            tokio::time::timeout(Duration::from_secs(5), async {
                while client
                    .cached_code_lenses
                    .lock()
                    .await
                    .matches(generation, uri)
                {
                    tokio::task::yield_now().await;
                }
            })
            .await
            .unwrap();
            drop(transport);
            let result = tokio::time::timeout(Duration::from_secs(5), execution)
                .await
                .unwrap()
                .unwrap();
            assert!(
                result
                    .unwrap_err()
                    .to_string()
                    .contains("changed before execution")
            );
            tokio::time::timeout(Duration::from_secs(5), invalidation)
                .await
                .unwrap()
                .unwrap();
            assert!(client.pending.lock().await.is_empty());
            assert_eq!(
                client
                    .request("test/executions", Value::Null)
                    .await
                    .unwrap(),
                json!(0)
            );
        }

        {
            let mut cache = client.cached_code_lenses.lock().await;
            assert!(cache.begin(30, uri));
            assert!(cache.replace(30, uri, vec![lens("Run")]));
        }
        let executing = client.clone();
        let execution = tokio::spawn(async move { executing.execute_code_lens(30, uri, 0).await });
        let event = tokio::time::timeout(Duration::from_secs(5), events.recv())
            .await
            .unwrap()
            .unwrap();
        assert!(matches!(event, ServerEvent::LogMessage { message, .. } if message == "executing"));
        // The command has been written, but the fixture deliberately withholds
        // its reply. Editing must still acquire both cache and transport now.
        tokio::time::timeout(
            Duration::from_secs(5),
            client.did_change(uri, 3, Some("later edit"), None),
        )
        .await
        .unwrap()
        .unwrap();
        client.notify("test/release", Value::Null).await.unwrap();
        assert!(
            tokio::time::timeout(Duration::from_secs(5), execution)
                .await
                .unwrap()
                .unwrap()
                .unwrap()
                .is_none()
        );
        assert_eq!(
            client
                .request("test/executions", Value::Null)
                .await
                .unwrap(),
            json!(1)
        );
        client.shutdown().await.unwrap();
    }
}

#[cfg(test)]
mod code_action_identity_tests {
    use super::*;

    #[test]
    fn action_watermark_survives_empty_error_and_document_invalidation() {
        let mut cache = CodeActionCache::default();
        let uri = "file:///first.rs";
        let action =
            lsp_types::CodeActionOrCommand::Command(Command::new("Run".into(), "run".into(), None));
        assert!(!cache.begin(0, uri));
        assert!(cache.begin(10, uri));
        assert!(cache.replace(10, uri, vec![action.clone()]));
        assert!(cache.action(10, uri, 0).is_ok());
        assert!(cache.action(10, "file:///other.rs", 0).is_err());
        assert!(cache.action(0, "", 0).is_err());
        assert!(cache.begin(11, uri)); // A pending or failed request clears old actions.
        assert!(cache.action(10, uri, 0).is_err());
        assert!(cache.action(11, uri, 0).is_err());
        assert!(!cache.replace(10, uri, vec![action.clone()]));
        assert!(cache.replace(11, uri, vec![]));
        assert!(cache.action(11, uri, 0).is_err());
        cache.invalidate_uri(uri);
        assert!(!cache.begin(11, uri));
        assert!(!cache.replace(11, uri, vec![action]));
        assert!(cache.begin(12, uri));
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn real_transport_rejects_reordered_null_error_and_resolved_stale_actions() {
        let server = r#"
import json,sys
pending=None
executions=0
def send(v):
    body=json.dumps(dict(jsonrpc='2.0',**v)).encode()
    sys.stdout.buffer.write(b'Content-Length: '+str(len(body)).encode()+b'\r\n\r\n'+body);sys.stdout.buffer.flush()
while True:
    h={}
    while True:
        line=sys.stdin.buffer.readline()
        if not line: sys.exit(0)
        if line in (b'\r\n',b'\n'): break
        k,v=line.decode().split(':',1);h[k.lower()]=v.strip()
    m=json.loads(sys.stdin.buffer.read(int(h['content-length'])))
    method=m.get('method');p=m.get('params',{})
    if method=='initialize': send(dict(id=m['id'],result={'capabilities':{'codeActionProvider':{'resolveProvider':True}}}))
    elif method=='textDocument/codeAction':
        line=p['range']['start']['line']
        if line==0:
            pending=m;send(dict(method='window/logMessage',params={'type':3,'message':'pending'}))
        elif line==2: send(dict(id=m['id'],result=None))
        elif line==3: send(dict(id=m['id'],error={'code':-32603,'message':'test error'}))
        elif line==4:
            d,=p['context']['diagnostics']
            assert p['context']['only']==['quickfix'] and d['data']=={'opaque':17}
            assert p['range']==d['range']
            send(dict(id=m['id'],result=[
                {'title':'Wrong action','kind':'refactor'},
                {'title':'Wrong diagnostic','kind':'quickfix','diagnostics':[dict(d,code='F402')]},
                {'title':'Unavailable','kind':'quickfix','disabled':{'reason':'stale'}},
                {'title':'Legacy','command':'do.stuff'},
                {'title':'Fix selected','kind':'quickfix.test','diagnostics':[d]}]))
        elif line==5:
            assert 'data' not in p['context']['diagnostics'][0]
            send(dict(id=m['id'],result=[]))
        else: send(dict(id=m['id'],result=[{'title':'Fresh','kind':'quickfix','data':{'uri':p['textDocument']['uri']}}]))
    elif method=='codeAction/resolve':
        pending=m;send(dict(method='window/logMessage',params={'type':3,'message':'pending'}))
    elif method=='test/release':
        if pending['method']=='codeAction/resolve':
            result=pending['params'];result['command']={'title':'Run','command':'test.run'}
        else: result=[{'title':'Old','command':'test.old'}]
        send(dict(id=pending['id'],result=result));pending=None
    elif method=='workspace/executeCommand':
        executions+=1;send(dict(id=m['id'],result=None))
    elif method=='test/executions': send(dict(id=m['id'],result=executions))
    elif method=='shutdown': send(dict(id=m['id'],result=None))
    elif method=='exit': break
"#;
        let (client, mut events) = LspClient::start(
            "action-test",
            "python3",
            &["-u".into(), "-c".into(), server.into()],
            "file:///tmp/",
            "/tmp",
            Some("/tmp"),
            None,
            None,
            Some(std::process::id()),
        )
        .await
        .unwrap();
        let uri = "file:///tmp/first.rs";
        let old_client = client.clone();
        let old = tokio::spawn(async move {
            old_client
                .code_action(1, uri, (0, 0, 0, 0), json!([]), None)
                .await
        });
        tokio::time::timeout(Duration::from_secs(5), events.recv())
            .await
            .unwrap()
            .unwrap();
        let fresh = client
            .code_action(2, "file:///tmp/other.rs", (1, 0, 1, 0), json!([]), None)
            .await
            .unwrap();
        assert_eq!(fresh[0].title, "Fresh");
        client.notify("test/release", json!({})).await.unwrap();
        assert!(old.await.unwrap().is_err());
        assert!(client.execute_code_action(1, uri, 0).await.is_err());
        assert!(client.execute_code_action(2, uri, 0).await.is_err());
        assert!(
            client
                .code_action(3, uri, (2, 0, 2, 0), json!([]), None)
                .await
                .unwrap()
                .is_empty()
        );
        assert!(
            client
                .execute_code_action(2, "file:///tmp/other.rs", 0)
                .await
                .is_err()
        );
        assert!(
            client
                .code_action(4, uri, (3, 0, 3, 0), json!([]), None)
                .await
                .is_err()
        );
        assert!(client.execute_code_action(3, uri, 0).await.is_err());
        for (offset, lifecycle) in ["open", "change", "close", "configuration"]
            .iter()
            .enumerate()
        {
            let generation = offset as u64 + 5;
            client
                .code_action(generation, uri, (1, 0, 1, 0), json!([]), None)
                .await
                .unwrap();
            let executing = client.clone();
            let task =
                tokio::spawn(
                    async move { executing.execute_code_action(generation, uri, 0).await },
                );
            tokio::time::timeout(Duration::from_secs(5), events.recv())
                .await
                .unwrap()
                .unwrap();
            // Changes in an unrelated document must preserve this identity.
            client
                .did_change("file:///tmp/unrelated.rs", 2, Some("new"), None)
                .await
                .unwrap();
            assert!(client.cached_actions.lock().await.matches(generation, uri));
            match *lifecycle {
                "open" => client.did_open(uri, "rust", 2, "new").await.unwrap(),
                "change" => client.did_change(uri, 2, Some("new"), None).await.unwrap(),
                "close" => client.did_close(uri).await.unwrap(),
                _ => client.did_change_configuration(None).await.unwrap(),
            }
            client.notify("test/release", json!({})).await.unwrap();
            assert!(task.await.unwrap().is_err(), "{lifecycle}");
        }
        assert_eq!(
            client.request("test/executions", json!({})).await.unwrap(),
            json!(0)
        );
        let diag = json!([{"line":4, "character":1, "end_line":4, "end_character":2,
            "message":"unused", "source":"test", "code":"F401", "severity":2, "data":{"opaque":17}}]);
        let span = (4, 1, 4, 2);
        let publisher = Some("action-test");
        assert!(
            client
                .code_action(9, uri, span, diag.clone(), Some("other"))
                .await
                .is_err()
        );
        assert!(
            client
                .code_action(10, uri, (4, 0, 4, 2), diag.clone(), publisher)
                .await
                .is_err()
        );
        let actions = client
            .code_action(11, uri, span, diag.clone(), publisher)
            .await
            .unwrap();
        assert_eq!(actions.len(), 1);
        assert_eq!(actions[0].title, "Fix selected");
        assert_eq!(actions[0].index, 0);
        client
            .code_action(12, uri, (5, 0, 5, 0), diag, None)
            .await
            .unwrap();
        // A document change while the command is waiting for a busy
        // transport must win before any execution bytes are written.
        {
            let mut cache = client.cached_actions.lock().await;
            assert!(cache.begin(20, uri));
            assert!(cache.replace(
                20,
                uri,
                vec![lsp_types::CodeActionOrCommand::Command(Command::new(
                    "Run".into(),
                    "run".into(),
                    None
                ))]
            ));
        }
        let transport = client.transport.lock().await;
        let executing = client.clone();
        let task = tokio::spawn(async move { executing.execute_code_action(20, uri, 0).await });
        tokio::time::timeout(Duration::from_secs(5), async {
            while client.pending.lock().await.is_empty() {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        let changing = client.clone();
        let change =
            tokio::spawn(async move { changing.did_change(uri, 3, Some("later"), None).await });
        tokio::time::timeout(Duration::from_secs(5), async {
            while client.cached_actions.lock().await.matches(20, uri) {
                tokio::task::yield_now().await;
            }
        })
        .await
        .unwrap();
        drop(transport);
        assert!(task.await.unwrap().is_err());
        change.await.unwrap().unwrap();
        assert_eq!(
            client.request("test/executions", json!({})).await.unwrap(),
            json!(0)
        );
        client.shutdown().await.unwrap();
    }
}

#[cfg(all(test, unix))]
mod save_pipeline_tests {
    use super::*;

    #[tokio::test]
    async fn imports_are_filtered_edit_only_and_never_execute_commands() {
        let server = r#"
import json,sys
executions=0
def send(v):
    body=json.dumps(dict(jsonrpc='2.0',**v)).encode()
    sys.stdout.buffer.write(b'Content-Length: '+str(len(body)).encode()+b'\r\n\r\n'+body);sys.stdout.buffer.flush()
while True:
    h={}
    while True:
        line=sys.stdin.buffer.readline()
        if not line: sys.exit(0)
        if line in (b'\r\n',b'\n'): break
        k,v=line.decode().split(':',1);h[k.lower()]=v.strip()
    m=json.loads(sys.stdin.buffer.read(int(h['content-length'])));p=m.get('params',{});method=m.get('method')
    if method=='initialize': send(dict(id=m['id'],result={'capabilities':{'codeActionProvider':{'resolveProvider':True}}}))
    elif method=='textDocument/codeAction':
        assert p['context']['only']==['source.organizeImports']
        uri=p['textDocument']['uri']
        action={'title':'Imports','kind':'source.organizeImports'}
        if 'resolve' in uri: action['data']={'uri':uri}
        elif 'command' in uri: action['command']={'title':'Run','command':'dangerous'}
        else:
            target='file:///other.rs' if 'cross' in uri else uri
            action['edit']={'changes':{target:[{'range':{'start':{'line':0,'character':0},'end':{'line':0,'character':0}},'newText':'use x;'}]}}
        actions=[action,action] if 'ambiguous' in uri else [action]
        send(dict(id=m['id'],result=actions))
    elif method=='codeAction/resolve':
        uri=p['data']['uri'];p['edit']={'changes':{uri:[{'range':{'start':{'line':0,'character':0},'end':{'line':0,'character':0}},'newText':'resolved'}]}}
        send(dict(id=m['id'],result=p))
    elif method=='workspace/executeCommand': executions+=1;send(dict(id=m['id'],result=None))
    elif method=='test/executions': send(dict(id=m['id'],result=executions))
    elif method=='shutdown': send(dict(id=m['id'],result=None))
    elif method=='exit': break
"#;
        let (client, _events) = LspClient::start(
            "save-test",
            "python3",
            &["-u".into(), "-c".into(), server.into()],
            "file:///tmp/",
            "/tmp",
            Some("/tmp"),
            None,
            None,
            Some(std::process::id()),
        )
        .await
        .unwrap();
        assert_eq!(
            client.organize_imports("file:///normal.rs").await.unwrap()[0].new_text,
            "use x;"
        );
        assert_eq!(
            client.organize_imports("file:///resolve.rs").await.unwrap()[0].new_text,
            "resolved"
        );
        for uri in [
            "file:///command.rs",
            "file:///cross.rs",
            "file:///ambiguous.rs",
        ] {
            assert!(client.organize_imports(uri).await.is_err(), "{uri}");
        }
        assert_eq!(
            client.request("test/executions", json!({})).await.unwrap(),
            json!(0)
        );
        client.shutdown().await.unwrap();
    }
}

#[cfg(all(test, unix))]
mod file_rename_tests {
    use super::*;

    #[tokio::test]
    async fn file_rename_transport_filters_directories_and_previews_text_edits() {
        let server = r#"
import json,sys
renamed=[]
def send(v):
    b=json.dumps(dict(jsonrpc='2.0',**v)).encode()
    sys.stdout.buffer.write(b'Content-Length: '+str(len(b)).encode()+b'\r\n\r\n'+b);sys.stdout.buffer.flush()
while True:
    h={}
    while True:
        line=sys.stdin.buffer.readline()
        if not line: sys.exit(0)
        if line in (b'\r\n',b'\n'): break
        k,v=line.decode().split(':',1);h[k.lower()]=v.strip()
    m=json.loads(sys.stdin.buffer.read(int(h['content-length'])))
    method=m.get('method'); p=m.get('params',{})
    if method=='initialize':
        assert p['capabilities']['workspace']['fileOperations']['willRename']
        assert not p['capabilities']['workspace']['fileOperations']['dynamicRegistration']
        filters=[{'scheme':'file','pattern':{'glob':'**/*.py','matches':'file'}},{'scheme':'file','pattern':{'glob':'**/pkg','matches':'folder'}}]
        send(dict(id=m['id'], result={'capabilities':{'workspace':{'fileOperations':{'willRename':{'filters':filters},'didRename':{'filters':filters}}}}}))
    elif method=='workspace/willRenameFiles':
        old=p['files'][0]['oldUri']
        if old.endswith('versioned.py'):
            result={'documentChanges':[{'textDocument':{'uri':old,'version':3},'edits':[]}]}
        else:
            result={'changes':{'file:///tmp/consumer.py':[{'range':{'start':{'line':0,'character':0},'end':{'line':0,'character':3}},'newText':'new'}]}}
        send(dict(id=m['id'],result=result))
    elif method=='workspace/didRenameFiles': renamed=p['files']
    elif method=='test/renamed': send(dict(id=m['id'],result=renamed))
    elif method=='shutdown': send(dict(id=m['id'],result=None))
    elif method=='exit': break
"#;
        let (client, _events) = LspClient::start(
            "rename-test",
            "python3",
            &["-u".into(), "-c".into(), server.into()],
            "file:///tmp/",
            "/tmp",
            Some("/tmp"),
            None,
            None,
            Some(std::process::id()),
        )
        .await
        .unwrap();
        assert!(
            client
                .matches_file_rename("file:///tmp/old.py", false, true)
                .await
        );
        assert!(
            client
                .matches_file_rename("file:///tmp/pkg", true, true)
                .await
        );
        assert!(
            !client
                .matches_file_rename("file:///tmp/pkg", false, true)
                .await
        );
        assert!(
            !client
                .matches_file_rename("file:///tmp/old.py", true, true)
                .await
        );
        assert!(
            !client
                .matches_file_rename("file:///elsewhere/old.py", false, true)
                .await
        );
        assert!(
            !client
                .matches_file_rename("file:///tmp/old.rs", false, true)
                .await
        );
        let edit = client
            .will_rename_files("file:///tmp/old.py", "file:///tmp/new.py")
            .await
            .unwrap()
            .unwrap();
        assert_eq!(edit.changes[0].uri, "file:///tmp/consumer.py");
        assert_eq!(edit.changes[0].edits[0].new_text, "new");
        assert!(
            client
                .will_rename_files("file:///tmp/versioned.py", "file:///tmp/new.py")
                .await
                .unwrap_err()
                .to_string()
                .contains("version-aware preview")
        );
        client
            .notify(
                "workspace/didRenameFiles",
                json!({"files":[{"oldUri":"file:///tmp/old.py","newUri":"file:///tmp/new.py"}]}),
            )
            .await
            .unwrap();
        assert_eq!(
            client.request("test/renamed", Value::Null).await.unwrap()[0]["newUri"],
            "file:///tmp/new.py"
        );
        client.shutdown().await.unwrap();
    }
}

#[cfg(all(test, unix))]
mod client_lifetime_tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;

    const SERVER: &str = r#"
import json, os, sys, time

def send(value):
    body = json.dumps(dict(jsonrpc='2.0', **value)).encode()
    sys.stdout.buffer.write(b'Content-Length: ' + str(len(body)).encode() + b'\r\n\r\n' + body)
    sys.stdout.buffer.flush()

while True:
    headers = {}
    while True:
        line = sys.stdin.buffer.readline()
        if not line:
            # Deliberately ignore EOF: cleanup must actually release and kill
            # the process, not merely rely on a cooperative language server.
            time.sleep(30)
            sys.exit(0)
        if line in (b'\r\n', b'\n'):
            break
        key, value = line.decode().split(':', 1)
        headers[key.lower()] = value.strip()
    msg = json.loads(sys.stdin.buffer.read(int(headers['content-length'])))
    method = msg.get('method')
    if method == 'initialize':
        with open(sys.argv[1], 'w') as f:
            f.write(str(os.getpid()))
        if sys.argv[2] == 'stall':
            time.sleep(30)
            sys.exit(0)
        send(dict(id=msg['id'], result={'capabilities': {}}))
    elif method == 'test/ping':
        send(dict(id=msg['id'], result='alive'))
    elif method == 'test/flood':
        for i in range(300):
            send(dict(method='window/logMessage', params={'type': 3, 'message': str(i)}))
    elif method == 'shutdown':
        send(dict(id=msg['id'], result=None))
    elif method == 'exit':
        break
"#;

    struct ServerFixture(std::path::PathBuf);

    impl ServerFixture {
        fn new() -> Self {
            static NEXT: AtomicUsize = AtomicUsize::new(0);
            let root = std::env::temp_dir().join(format!(
                "simplecc-client-lifetime-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            std::fs::create_dir_all(&root).unwrap();
            Self(root)
        }

        fn pid_file(&self) -> String {
            self.0.join("server.pid").to_string_lossy().into_owned()
        }

        async fn wait_started(&self) -> i32 {
            tokio::time::timeout(Duration::from_secs(5), async {
                loop {
                    if let Ok(text) = std::fs::read_to_string(self.pid_file())
                        && let Ok(pid) = text.parse()
                    {
                        return pid;
                    }
                    tokio::time::sleep(Duration::from_millis(10)).await;
                }
            })
            .await
            .expect("test server did not receive initialize")
        }
    }

    impl Drop for ServerFixture {
        fn drop(&mut self) {
            if let Ok(text) = std::fs::read_to_string(self.pid_file())
                && let Ok(pid) = text.parse::<i32>()
            {
                // Best-effort test cleanup if an old implementation leaks.
                unsafe {
                    libc::kill(pid, libc::SIGTERM);
                }
            }
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    async fn start_server(
        pid_file: String,
        stall: bool,
    ) -> Result<(LspClient, mpsc::Receiver<ServerEvent>)> {
        LspClient::start(
            "lifetime-test",
            "python3",
            &[
                "-u".into(),
                "-c".into(),
                SERVER.into(),
                pid_file,
                if stall { "stall" } else { "ready" }.into(),
            ],
            "file:///tmp/",
            "/tmp",
            Some("/tmp"),
            None,
            None,
            Some(std::process::id()),
        )
        .await
    }

    async fn assert_reaped(pid: i32) {
        tokio::time::timeout(Duration::from_secs(5), async {
            loop {
                if unsafe { libc::kill(pid, 0) } == -1
                    && std::io::Error::last_os_error().raw_os_error() == Some(libc::ESRCH)
                {
                    break;
                }
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("language server outlived its last client owner");
    }

    #[tokio::test]
    async fn a_retired_service_reaps_its_lsp_while_the_runtime_is_still_live() {
        use tokio::io::AsyncWriteExt;

        for mode in ["ready", "stall"] {
            let fixture = ServerFixture::new();
            let config = fixture.0.join("test-config.json");
            let servers = json!({
                "languageServers": {
                    "lifetime-test": {
                        "command": "python3",
                        "args": ["-u", "-c", SERVER, fixture.pid_file(), mode],
                        "filetypes": ["test"]
                    }
                }
            });
            std::fs::write(&config, servers.to_string()).unwrap();
            let initialize =
                json!({"type":"initialize", "id":1, "root":fixture.0, "config_path":config});
            let open = json!({
                "type":"textDocument/didOpen", "id":2, "version":1, "text":"",
                "uri":url::Url::from_file_path(fixture.0.join("sample.test")).unwrap().as_str(),
                "languageId":"test"
            });
            let (mut client, input) = tokio::io::duplex(8192);
            let task = tokio::spawn(crate::serve(input, tokio::io::sink()));
            client
                .write_all(format!("{initialize}\n{open}\n").as_bytes())
                .await
                .unwrap();
            let pid = fixture.wait_started().await;
            if mode == "stall" {
                task.abort();
                assert!(task.await.unwrap_err().is_cancelled());
            } else {
                drop(client);
                tokio::time::timeout(Duration::from_secs(5), task)
                    .await
                    .expect("service did not drain on EOF")
                    .unwrap()
                    .unwrap();
            }
            assert_reaped(pid).await;
        }
    }

    #[tokio::test]
    async fn cancelled_initialize_releases_dispatcher_and_server() {
        let fixture = ServerFixture::new();
        let start = tokio::spawn(start_server(fixture.pid_file(), true));
        let pid = fixture.wait_started().await;
        start.abort();
        assert!(matches!(start.await, Err(error) if error.is_cancelled()));
        assert_reaped(pid).await;
    }

    #[tokio::test]
    async fn last_client_drop_releases_server_but_other_clones_keep_it_usable() {
        let fixture = ServerFixture::new();
        let (client, mut events) = start_server(fixture.pid_file(), false).await.unwrap();
        let pid = fixture.wait_started().await;
        let survivor = client.clone();
        drop(client);
        assert_eq!(
            survivor.request("test/ping", Value::Null).await.unwrap(),
            "alive"
        );
        drop(survivor);
        assert_reaped(pid).await;
        assert!(matches!(
            tokio::time::timeout(Duration::from_secs(1), events.recv())
                .await
                .expect("dispatcher lost its final status"),
            Some(ServerEvent::Stopped { .. })
        ));
        assert!(events.recv().await.is_none());
    }

    #[tokio::test]
    async fn explicit_shutdown_remains_usable_with_multiple_client_clones() {
        let fixture = ServerFixture::new();
        let (client, _events) = start_server(fixture.pid_file(), false).await.unwrap();
        let pid = fixture.wait_started().await;
        let other = client.clone();
        client.shutdown().await.unwrap();
        assert!(!other.is_alive());
        other.shutdown().await.unwrap();
        assert_reaped(pid).await;
    }

    #[tokio::test]
    async fn last_client_drop_reaps_server_even_when_editor_event_queue_is_full() {
        let fixture = ServerFixture::new();
        let (client, mut events) = start_server(fixture.pid_file(), false).await.unwrap();
        let pid = fixture.wait_started().await;
        client.notify("test/flood", Value::Null).await.unwrap();
        tokio::time::timeout(Duration::from_secs(5), async {
            while events.len() < 256 {
                tokio::time::sleep(Duration::from_millis(10)).await;
            }
        })
        .await
        .expect("test server did not fill event queue");
        drop(client);
        assert_reaped(pid).await;
        let stopped = tokio::time::timeout(Duration::from_secs(5), async {
            let mut stopped = 0;
            while let Some(event) = events.recv().await {
                if matches!(event, ServerEvent::Stopped { .. }) {
                    stopped += 1;
                }
            }
            stopped
        })
        .await
        .expect("dispatcher did not close after draining events");
        assert_eq!(stopped, 1);
    }
}
