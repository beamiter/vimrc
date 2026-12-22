use anyhow::Result;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use std::time::Duration;

use super::config::{Config, ProjectApproval, RemoteConfig};
use super::lsp::client::{LspClient, ServerEvent};

const EVENT_SEND_TIMEOUT: Duration = Duration::from_secs(2);

#[derive(Debug)]
pub struct EventSendError;

/// Shared, ordered path from every daemon producer to Vim's stdout writer.
///
/// Registry and LSP forwarding code used to hold the raw bounded sender and
/// could wait on it forever. In particular, didOpen runs inline to preserve
/// document order, so one full stdout queue prevented the stdin loop from ever
/// observing EOF. Every reliable send now has the same deadline and trips one
/// shared fail-closed bit; the request loop notices that bit and shuts down.
#[derive(Clone)]
pub struct EventTx {
    sender: tokio::sync::mpsc::Sender<String>,
    stalled: Arc<AtomicBool>,
    stalled_notify: Arc<tokio::sync::Notify>,
}

impl EventTx {
    pub fn new(sender: tokio::sync::mpsc::Sender<String>) -> Self {
        Self {
            sender,
            stalled: Arc::new(AtomicBool::new(false)),
            stalled_notify: Arc::new(tokio::sync::Notify::new()),
        }
    }

    pub fn is_stalled(&self) -> bool {
        self.stalled.load(Ordering::Acquire)
    }

    pub fn mark_stalled(&self) {
        if !self.stalled.swap(true, Ordering::AcqRel) {
            // notify_one stores a permit when the stdin waiter has created but
            // not yet polled its Notified future; notify_waiters would lose
            // that transition in precisely that window.
            self.stalled_notify.notify_one();
        }
    }

    pub async fn wait_stalled(&self) {
        loop {
            // Register before checking the bit so a transition between the
            // check and await cannot be lost.
            let notified = self.stalled_notify.notified();
            if self.is_stalled() {
                return;
            }
            notified.await;
        }
    }

    pub async fn send(&self, line: String) -> Result<(), EventSendError> {
        if self.is_stalled() {
            return Err(EventSendError);
        }
        match tokio::time::timeout(EVENT_SEND_TIMEOUT, self.sender.send(line)).await {
            Ok(Ok(())) => Ok(()),
            Ok(Err(_)) | Err(_) => {
                self.mark_stalled();
                Err(EventSendError)
            }
        }
    }

    /// Immediate best-effort path used for supersedable progress and by the
    /// daemon before it hands a temporary full queue to the reliable send path.
    pub fn try_send(
        &self,
        line: String,
    ) -> Result<(), tokio::sync::mpsc::error::TrySendError<String>> {
        if self.is_stalled() {
            return Err(tokio::sync::mpsc::error::TrySendError::Closed(line));
        }
        self.sender.try_send(line)
    }
}

/// Manages multiple LSP server instances.
pub struct Registry {
    config: Config,
    /// server_name -> LspClient
    clients: HashMap<String, Arc<LspClient>>,
    /// filetype -> list of server_names (supports multi-server per filetype)
    ft_map: HashMap<String, Vec<String>>,
    root_dir: String,
    remote: Option<RemoteConfig>,
    event_tx: EventTx,
}

impl Registry {
    pub fn new(
        config: Config,
        root_dir: String,
        remote: Option<RemoteConfig>,
        event_tx: EventTx,
    ) -> Self {
        Self {
            config,
            clients: HashMap::new(),
            ft_map: HashMap::new(),
            root_dir,
            remote,
            event_tx,
        }
    }

    /// Ensure the server for a given filetype is started. Returns server name if available.
    pub async fn ensure_server(
        &mut self,
        filetype: &str,
        document_uri: &str,
    ) -> Result<Option<String>> {
        self.prune_dead_clients();

        // Already mapped and running?
        if let Some(names) = self.ft_map.get(filetype)
            && let Some(name) = names.first()
            && self.clients.contains_key(name)
        {
            return Ok(Some(name.clone()));
        }

        // Find server config
        let (name, cfg) = match self.config.server_for_filetype(filetype) {
            Some((n, c)) => (n.to_string(), c.clone()),
            None => return Ok(None),
        };

        // Already started?
        if self.clients.contains_key(&name) {
            let names = self.ft_map.entry(filetype.to_string()).or_default();
            if !names.contains(&name) {
                names.push(name.clone());
            }
            return Ok(Some(name));
        }

        // Resolve command: PATH -> absolute path -> managed install
        let resolved_cmd = match &self.remote {
            Some(_) => cfg.command.clone(),
            None => match resolve_command(&name, &cfg.command).await {
                Some(cmd) => cmd,
                None => {
                    eprintln!("[simplecc] command not found: {}", cfg.command);
                    let installable = super::installer::is_known_server(&name);
                    let event = serde_json::json!({
                        "type": "serverStatus",
                        "server": name,
                        "status": "notFound",
                        "message": format!("command not found: {}", cfg.command),
                        "installable": installable,
                    });
                    let _ = self
                        .event_tx
                        .send(serde_json::to_string(&event).unwrap())
                        .await;
                    return Ok(None);
                }
            },
        };

        // Server-specific readiness check: julia-lsp needs LanguageServer.jl in
        // the dedicated @simplecc environment. The `julia` binary resolves fine,
        // so without this check we'd spawn a process that immediately dies.
        if self.remote.is_none()
            && name == "julia-lsp"
            && !super::installer::is_julia_lsp_installed()
        {
            eprintln!("[simplecc] julia-lsp: LanguageServer.jl not found in @simplecc environment");
            let event = serde_json::json!({
                "type": "serverStatus",
                "server": name,
                "status": "notFound",
                "message": "LanguageServer.jl is not installed in the @simplecc environment",
                "installable": true,
            });
            let _ = self
                .event_tx
                .send(serde_json::to_string(&event).unwrap())
                .await;
            return Ok(None);
        }

        // Start server
        let server_root = if self.remote.is_some() {
            PathBuf::from(&self.root_dir)
        } else {
            server_root_path(&self.root_dir, document_uri, &cfg.root_patterns)
        };
        let root_uri = directory_uri(&server_root)?;
        let root_path = server_root.to_string_lossy().into_owned();
        let (launch_cmd, launch_args, launch_cwd) = match &self.remote {
            Some(remote) => remote_command(remote, &resolved_cmd, &cfg.args)?,
            None => (resolved_cmd, cfg.args.clone(), Some(root_path.as_str())),
        };
        let event_tx = self.event_tx.clone();

        // Notify starting
        let status_event = serde_json::json!({
            "type": "serverStatus",
            "server": &name,
            "status": "starting",
        });
        if event_tx
            .send(serde_json::to_string(&status_event).unwrap())
            .await
            .is_err()
        {
            return Ok(None);
        }

        match LspClient::start(
            &name,
            &launch_cmd,
            &launch_args,
            &root_uri,
            &root_path,
            launch_cwd,
            cfg.effective_initialization_options(&name),
            cfg.effective_settings(&name),
            self.remote.is_none().then_some(std::process::id()),
        )
        .await
        {
            Ok((client, event_rx)) => {
                let client = Arc::new(client);
                self.clients.insert(name.clone(), client.clone());
                let names = self.ft_map.entry(filetype.to_string()).or_default();
                if !names.contains(&name) {
                    names.push(name.clone());
                }

                // Spawn event forwarder with the receiver directly (no client lock needed)
                let server_name = name.clone();
                let server_filetypes = cfg.filetypes.clone();
                let event_tx2 = self.event_tx.clone();
                tokio::spawn(async move {
                    forward_server_events(event_rx, &server_name, &server_filetypes, event_tx2)
                        .await;
                });

                // Notify running.  The capabilities travel with it because the
                // editor has to know, before it issues a request, whether this
                // server can answer at all: 'formatexpr' hands `gq` back to
                // Vim when there is no range formatting, and :SimpleCCHealth
                // reports what the server actually provides.
                //
                // The filetypes travel with it for the same reason one level
                // up.  "Can this server answer" is only half the question, and
                // the half the editor cannot work out for itself is "does any
                // server serve *this buffer* at all": without it the editor
                // claimed `gq` in a markdown buffer on the strength of a
                // running rust-analyzer, and then had nowhere to send the
                // range.  'stopped' has carried this list all along.
                // workspace/symbol goes only to the primary server. A server
                // started for another filetype may overlap without owning it.
                let primary_filetypes: Vec<_> = cfg
                    .filetypes
                    .iter()
                    .filter(|ft| {
                        self.config
                            .server_for_filetype(ft)
                            .is_some_and(|(primary, _)| primary == name)
                    })
                    .collect();
                let status_event = serde_json::json!({
                    "type": "serverStatus",
                    "server": &name,
                    "status": "running",
                    "filetypes": &cfg.filetypes,
                    "primary_filetypes": primary_filetypes,
                    "capabilities": client.editor_capabilities().await,
                });
                let _ = event_tx
                    .send(serde_json::to_string(&status_event).unwrap())
                    .await;

                Ok(Some(name))
            }
            Err(e) => {
                eprintln!("[simplecc] failed to start {name}: {e}");
                let status_event = serde_json::json!({
                    "type": "serverStatus",
                    "server": &name,
                    "status": "error",
                    "message": e.to_string(),
                });
                let _ = event_tx
                    .send(serde_json::to_string(&status_event).unwrap())
                    .await;
                Ok(None)
            }
        }
    }

    /// Get the primary client for a filetype, if started.
    pub fn client_for_filetype(&self, filetype: &str) -> Option<Arc<LspClient>> {
        let names = self.ft_map.get(filetype)?;
        let name = names.first()?;
        self.clients
            .get(name)
            .filter(|client| client.is_alive())
            .cloned()
    }

    /// Name of the server `client_for_filetype` would return. Pull
    /// diagnostics have to be attributed to the same publisher as this
    /// server's pushed ones, or the editor files them twice.
    pub fn primary_server_name(&self, filetype: &str) -> Option<String> {
        let names = self.ft_map.get(filetype)?;
        let name = names.first()?;
        self.clients
            .get(name)
            .filter(|client| client.is_alive())
            .map(|_| name.clone())
    }

    /// Get all clients for a filetype (for multi-server support).
    pub fn clients_for_filetype(&self, filetype: &str) -> Vec<Arc<LspClient>> {
        if let Some(names) = self.ft_map.get(filetype) {
            names
                .iter()
                .filter_map(|name| self.clients.get(name))
                .filter(|client| client.is_alive())
                .cloned()
                .collect()
        } else {
            vec![]
        }
    }

    /// All running clients. Used for notifications (such as watched-file
    /// changes) whose routing is determined by dynamic server registration
    /// rather than the saved buffer's filetype.
    pub fn active_clients(&self) -> Vec<Arc<LspClient>> {
        self.clients
            .values()
            .filter(|client| client.is_alive())
            .cloned()
            .collect()
    }

    /// Reload configuration and update every running server in place. New
    /// server instances also use the replacement config through `self.config`.
    ///
    /// `remote_config` is the remote workspace's simplecc.json text, exactly
    /// as `initialize` received it: for a remote workspace `root_dir` is a
    /// path on the other host, so searching the local filesystem under it
    /// would silently replace the running remote settings with local
    /// defaults (or this machine's ~/.config/simplecc/simplecc.json).
    pub async fn reload_configuration(
        &mut self,
        config_path: Option<&str>,
        remote_config: Option<&str>,
        approval: Option<&ProjectApproval>,
    ) -> Result<usize> {
        self.prune_dead_clients();
        let config = Config::load_workspace(
            &self.root_dir,
            config_path,
            self.remote.as_ref(),
            remote_config,
            approval,
        )?;
        let updates: Vec<_> = self
            .clients
            .iter()
            .map(|(name, client)| {
                (
                    client.clone(),
                    config
                        .language_servers
                        .get(name)
                        .and_then(|server| server.effective_settings(name)),
                )
            })
            .collect();

        self.config = config;
        for (client, settings) in &updates {
            client.did_change_configuration(settings.clone()).await?;
        }
        Ok(updates.len())
    }

    /// Get the client for a server name.
    pub fn client_by_name(&self, name: &str) -> Option<Arc<LspClient>> {
        self.clients
            .get(name)
            .filter(|client| client.is_alive())
            .cloned()
    }

    /// Shutdown all servers.
    pub async fn shutdown_all(&mut self) {
        for (name, client) in self.clients.drain() {
            if crate::debug_enabled() {
                eprintln!("[simplecc] shutting down {name}");
            }
            let _ = client.shutdown().await;
        }
    }

    /// List all active servers.
    #[allow(dead_code)]
    pub fn active_servers(&self) -> Vec<String> {
        self.clients
            .iter()
            .filter(|(_, client)| client.is_alive())
            .map(|(name, _)| name.clone())
            .collect()
    }

    fn prune_dead_clients(&mut self) {
        self.clients.retain(|_, client| client.is_alive());
        let live_names: HashSet<_> = self.clients.keys().cloned().collect();
        self.ft_map.retain(|_, names| {
            names.retain(|name| live_names.contains(name));
            !names.is_empty()
        });
    }
}

fn shell_quote(value: &str) -> String {
    format!("'{}'", value.replace('\'', "'\\''"))
}

fn remote_command<'a>(
    remote: &RemoteConfig,
    command: &str,
    args: &[String],
) -> Result<(String, Vec<String>, Option<&'a str>)> {
    if let Some(runtime) = remote.runtime.as_deref().filter(|path| !path.is_empty()) {
        let mut runtime_args = vec![
            "exec".to_string(),
            "--kind".to_string(),
            remote.kind.clone(),
            "--target".to_string(),
            remote.target.clone(),
            "--root".to_string(),
            remote.root.clone(),
            "--".to_string(),
            command.to_string(),
        ];
        if remote.runtime_jvide {
            runtime_args.insert(0, "simpleremote".to_string());
        }
        runtime_args.extend(args.iter().cloned());
        return Ok((runtime.to_string(), runtime_args, None));
    }
    let server = std::iter::once(command)
        .chain(args.iter().map(String::as_str))
        .map(shell_quote)
        .collect::<Vec<_>>()
        .join(" ");
    let script = format!(
        "cd {} && if [ -d .venv/bin ]; then PATH=\"$PWD/.venv/bin:$PATH\"; export PATH; fi; exec {server}",
        shell_quote(&remote.root)
    );
    match remote.kind.as_str() {
        "ssh" => Ok((
            "ssh".to_string(),
            vec![
                "-T".to_string(),
                remote.target.clone(),
                "sh".to_string(),
                "-c".to_string(),
                shell_quote(&script),
            ],
            None,
        )),
        "docker" => Ok((
            "docker".to_string(),
            vec![
                "exec".to_string(),
                "-i".to_string(),
                remote.target.clone(),
                "sh".to_string(),
                "-c".to_string(),
                script,
            ],
            None,
        )),
        kind => anyhow::bail!("unsupported remote transport: {kind}"),
    }
}

/// Forward server events (diagnostics, messages) to Vim via stdout.
/// Takes the receiver directly — no client lock needed, eliminating deadlocks.
async fn forward_server_events(
    mut event_rx: tokio::sync::mpsc::Receiver<ServerEvent>,
    server_name: &str,
    server_filetypes: &[String],
    event_tx: EventTx,
) {
    while let Some(event) = event_rx.recv().await {
        match event {
            ServerEvent::Diagnostics { uri, diagnostics } => {
                // The publisher's name is what keeps two servers for one
                // filetype from overwriting each other: each publish replaces
                // that server's whole set for the file, never the other's.
                let ev = serde_json::json!({
                    "type": "diagnostics",
                    "server": server_name,
                    "uri": uri,
                    "items": diagnostics,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
            ServerEvent::LogMessage { level, message } => {
                let ev = serde_json::json!({
                    "type": "log",
                    "server": server_name,
                    "level": level,
                    "message": message,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
            ServerEvent::ShowMessage { level, message } => {
                let ev = serde_json::json!({
                    "type": "showMessage",
                    "server": server_name,
                    "level": level,
                    "message": message,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
            ServerEvent::Progress {
                token,
                kind,
                title,
                message,
                percentage,
            } => {
                let ev = serde_json::json!({
                    "type": "progress",
                    "server": server_name,
                    "token": token,
                    "kind": kind,
                    "title": title,
                    "message": message,
                    "percentage": percentage,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
            ServerEvent::ApplyEdit { id, edit } => {
                // requestId lets the editor route its actual apply outcome
                // back to the waiting server through a server/response call.
                let ev = serde_json::json!({
                    "type": "applyEdit",
                    "server": server_name,
                    "requestId": id,
                    "edit": edit,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
            ServerEvent::ShowMessageRequest {
                id,
                level,
                message,
                actions,
            } => {
                let ev = serde_json::json!({
                    "type": "showMessageRequest",
                    "server": server_name,
                    "requestId": id,
                    "level": level,
                    "message": message,
                    "actions": actions,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
            ServerEvent::ShowDocument {
                uri,
                external,
                take_focus,
                selection,
            } => {
                let ev = serde_json::json!({
                    "type": "showDocument",
                    "server": server_name,
                    "uri": uri,
                    "external": external,
                    "takeFocus": take_focus,
                    "selection": selection,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
            ServerEvent::Refresh { what } => {
                let ev = serde_json::json!({
                    "type": "refresh",
                    "server": server_name,
                    "what": what,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
            ServerEvent::Stopped { message } => {
                // Filetypes let the editor re-open matching buffers, which
                // flows through ensure_server and effectively restarts the
                // crashed server.
                let ev = serde_json::json!({
                    "type": "serverStatus",
                    "server": server_name,
                    "status": "stopped",
                    "message": message,
                    "filetypes": server_filetypes,
                });
                let _ = event_tx.send(serde_json::to_string(&ev).unwrap()).await;
            }
        }
    }
}

fn absolute_workspace_path(root: &str) -> PathBuf {
    let root = PathBuf::from(root);
    std::fs::canonicalize(&root).unwrap_or_else(|_| {
        if root.is_absolute() {
            root
        } else {
            std::env::current_dir()
                .unwrap_or_else(|_| PathBuf::from("/"))
                .join(root)
        }
    })
}

/// Find the nearest configured project marker for the first document that
/// starts a server. When the document belongs to the daemon workspace, never
/// walk above that workspace boundary.
fn server_root_path(root: &str, document_uri: &str, root_patterns: &[String]) -> PathBuf {
    let workspace_root = absolute_workspace_path(root);
    if root_patterns.is_empty() {
        return workspace_root;
    }

    let Some(document_path) = url::Url::parse(document_uri)
        .ok()
        .and_then(|uri| uri.to_file_path().ok())
    else {
        return workspace_root;
    };
    let Some(mut directory) = document_path.parent().map(Path::to_path_buf) else {
        return workspace_root;
    };
    if let Ok(canonical) = std::fs::canonicalize(&directory) {
        directory = canonical;
    }

    let boundary = directory
        .starts_with(&workspace_root)
        .then_some(workspace_root.as_path());
    loop {
        if root_patterns
            .iter()
            .any(|pattern| directory.join(pattern).exists())
        {
            return directory;
        }
        if boundary == Some(directory.as_path()) || !directory.pop() {
            break;
        }
    }
    workspace_root
}

fn directory_uri(path: &Path) -> Result<String> {
    url::Url::from_directory_path(path)
        .map(|uri| uri.to_string())
        .map_err(|()| {
            anyhow::anyhow!(
                "workspace root is not an absolute file path: {}",
                path.display()
            )
        })
}

/// A command candidate produced by the synchronous filesystem probes.
enum ResolvedCommand {
    /// Trusted directly: a managed install or an explicit absolute path.
    Trusted(String),
    /// Found on PATH; must still prove it is not a broken proxy.
    Unverified(PathBuf),
}

/// Resolve the actual command path: check managed installs first, then PATH.
/// Managed installs take priority because PATH may contain broken proxies
/// (e.g. rustup shims for components not installed in the toolchain).
async fn resolve_command(server_name: &str, cmd: &str) -> Option<String> {
    // Install probes and PATH scans are synchronous filesystem work; keep
    // them off the async workers that serve interactive requests.
    let candidate = {
        let server_name = server_name.to_string();
        let cmd = cmd.to_string();
        tokio::task::spawn_blocking(move || {
            // 1. Check managed install directory first
            // Julia's managed marker is a Project.toml rather than an executable.
            if server_name != "julia-lsp"
                && super::installer::is_server_installed(&server_name)
                && let Some(path) = super::installer::installed_binary_path(&server_name)
            {
                return Some(ResolvedCommand::Trusted(path.to_string_lossy().to_string()));
            }
            // 2. Check if it's an absolute path
            if Path::new(&cmd).is_absolute() && Path::new(&cmd).exists() {
                return Some(ResolvedCommand::Trusted(cmd));
            }
            // 3. Search PATH
            which::which(&cmd).ok().map(ResolvedCommand::Unverified)
        })
        .await
        .ok()??
    };

    match candidate {
        ResolvedCommand::Trusted(path) => Some(path),
        ResolvedCommand::Unverified(path) => {
            // pyright-langserver intentionally has no `--version` mode; without a
            // transport flag it exits non-zero even when the installation is valid.
            if server_name == "pyright" || verify_executable(&path).await {
                Some(path.to_string_lossy().to_string())
            } else {
                None
            }
        }
    }
}

/// Verify a binary is actually runnable (not a broken rustup shim, etc.)
async fn verify_executable(path: &Path) -> bool {
    // If it's a symlink, check if the target resolves.
    // Rustup proxies are symlinks to `rustup` itself, which then fails.
    // Quick heuristic: try running with --version and check exit code.
    let mut command = tokio::process::Command::new(path);
    command
        .arg("--version")
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .kill_on_drop(true);
    let Ok(mut child) = command.spawn() else {
        return false;
    };
    match tokio::time::timeout(Duration::from_secs(3), child.wait()).await {
        Ok(Ok(status)) => status.success(),
        Ok(Err(_)) => false,
        Err(_) => {
            let _ = child.kill().await;
            false
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn directory_uri_percent_encodes_reserved_path_characters() {
        let uri = directory_uri(Path::new("/tmp/Simple CC#workspace")).unwrap();
        assert_eq!(uri, "file:///tmp/Simple%20CC%23workspace/");
    }

    fn remote(kind: &str, runtime: Option<&str>) -> RemoteConfig {
        RemoteConfig {
            kind: kind.to_string(),
            target: "dev-box".to_string(),
            root: "/srv/app".to_string(),
            runtime: runtime.map(str::to_string),
            runtime_jvide: false,
        }
    }

    #[tokio::test]
    async fn registry_event_send_fails_closed_under_stdout_backpressure() {
        let config = Config::parse(
            r#"{
                "languageServers": {
                    "stall-test": {
                        "command": "never-run",
                        "filetypes": ["stall-test"]
                    }
                }
            }"#,
        )
        .unwrap();
        let (sender, mut rx) = tokio::sync::mpsc::channel(1);
        let events = EventTx::new(sender);
        events.send("already queued".to_string()).await.unwrap();
        let mut registry = Registry::new(
            config,
            "/workspace".to_string(),
            Some(remote("ssh", Some("/definitely/not-a-simplecc-runtime"))),
            events.clone(),
        );

        let result = tokio::time::timeout(
            Duration::from_secs(3),
            registry.ensure_server("stall-test", "file:///workspace/stall.test"),
        )
        .await
        .expect("Registry event delivery observes its own deadline")
        .unwrap();

        assert!(result.is_none());
        assert!(events.is_stalled());
        assert_eq!(rx.recv().await.as_deref(), Some("already queued"));
    }

    #[test]
    fn jvide_transport_prefix_keeps_argv_intact() {
        let mut r = remote("docker", Some("/tmp/custom location/JVide"));
        r.runtime_jvide = true;
        let (program, args, _) = remote_command(&r, "clangd", &[]).unwrap();
        assert_eq!(program, "/tmp/custom location/JVide");
        assert_eq!(&args[..3], &["simpleremote", "exec", "--kind"]);
        assert_eq!(args.last().unwrap(), "clangd");
    }

    #[test]
    fn remote_command_uses_the_runtime_exec_contract_when_available() {
        let args = vec!["--stdio".to_string(), "--log level".to_string()];
        let (program, argv, cwd) = remote_command(
            &remote("ssh", Some("/opt/simpleremote-daemon")),
            "pyright-langserver",
            &args,
        )
        .unwrap();

        assert_eq!(program, "/opt/simpleremote-daemon");
        // The runtime quotes each element for the remote shell individually,
        // so arguments travel as a real argv: nothing here is re-joined.
        assert_eq!(
            argv,
            vec![
                "exec",
                "--kind",
                "ssh",
                "--target",
                "dev-box",
                "--root",
                "/srv/app",
                "--",
                "pyright-langserver",
                "--stdio",
                "--log level",
            ]
        );
        // The runtime changes into the workspace itself; a local cwd would
        // have to exist on this machine.
        assert!(cwd.is_none());
    }

    #[test]
    fn remote_command_falls_back_to_ssh_and_docker_without_a_runtime() {
        let args = vec!["--stdio".to_string()];

        let (program, argv, cwd) =
            remote_command(&remote("ssh", None), "pyright-langserver", &args).unwrap();
        assert_eq!(program, "ssh");
        assert!(cwd.is_none());
        assert_eq!(&argv[..4], ["-T", "dev-box", "sh", "-c"]);
        // OpenSSH re-joins the remote command through the login shell, so
        // the whole script is one quoted word; it changes into the workspace,
        // prefers the project .venv, and exec's the quoted server argv.
        let script = &argv[4];
        assert!(
            script.starts_with('\''),
            "quoted for the login shell: {script}"
        );
        assert!(script.contains("cd '\\''/srv/app'\\''"), "{script}");
        assert!(script.contains(".venv/bin"), "{script}");
        assert!(
            script.contains("exec '\\''pyright-langserver'\\'' '\\''--stdio'\\''"),
            "{script}"
        );

        let (program, argv, cwd) =
            remote_command(&remote("docker", None), "pyright-langserver", &args).unwrap();
        assert_eq!(program, "docker");
        assert!(cwd.is_none());
        assert_eq!(&argv[..5], ["exec", "-i", "dev-box", "sh", "-c"]);
        // docker exec passes argv through unchanged: no outer quoting layer.
        let script = &argv[5];
        assert!(script.starts_with("cd '/srv/app' && "), "{script}");
        assert!(
            script.ends_with("exec 'pyright-langserver' '--stdio'"),
            "{script}"
        );

        // An empty runtime path means "no runtime", not a program called "".
        let (program, _, _) =
            remote_command(&remote("ssh", Some("")), "pyright-langserver", &args).unwrap();
        assert_eq!(program, "ssh");

        assert!(remote_command(&remote("telnet", None), "x", &[]).is_err());
    }

    #[test]
    fn root_patterns_choose_the_nearest_marker_without_crossing_workspace() {
        let unique = format!(
            "simplecc-registry-root-{}-{}",
            std::process::id(),
            std::thread::current().name().unwrap_or("test")
        );
        let workspace = std::env::temp_dir().join(unique);
        let package = workspace.join("packages/app");
        std::fs::create_dir_all(package.join("src")).unwrap();
        std::fs::write(package.join("Cargo.toml"), "[package]\nname='app'\n").unwrap();
        let document_uri = url::Url::from_file_path(package.join("src/main.rs"))
            .unwrap()
            .to_string();

        let selected = server_root_path(
            workspace.to_str().unwrap(),
            &document_uri,
            &["Cargo.toml".to_string()],
        );

        // server_root_path canonicalizes, and on macOS std::env::temp_dir()
        // hands back /var/folders/... which is a symlink to /private/var/...,
        // so the expectation has to be canonicalized too. The sibling test
        // below already does this.
        assert_eq!(selected, std::fs::canonicalize(&package).unwrap());
        std::fs::remove_dir_all(workspace).unwrap();
    }

    #[test]
    fn root_patterns_do_not_select_a_marker_above_the_workspace() {
        let unique = format!(
            "simplecc-registry-boundary-{}-{}",
            std::process::id(),
            std::thread::current().name().unwrap_or("test")
        );
        let sandbox = std::env::temp_dir().join(unique);
        let workspace = sandbox.join("workspace");
        let source = workspace.join("src");
        std::fs::create_dir_all(&source).unwrap();
        std::fs::write(sandbox.join("Cargo.toml"), "[workspace]\n").unwrap();
        let document_uri = url::Url::from_file_path(source.join("main.rs"))
            .unwrap()
            .to_string();

        let selected = server_root_path(
            workspace.to_str().unwrap(),
            &document_uri,
            &["Cargo.toml".to_string()],
        );

        assert_eq!(selected, std::fs::canonicalize(&workspace).unwrap());
        std::fs::remove_dir_all(sandbox).unwrap();
    }
}
