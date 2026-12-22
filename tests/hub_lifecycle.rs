//! Shared-session shutdown and backpressure, using actual blocking subprocesses.
#![cfg(unix)]

use serde_json::json;
use std::{fs, path::Path, process::Stdio, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    process::{Child, Command},
    time::{sleep, timeout},
};

fn hub() -> Child {
    Command::new(env!("CARGO_BIN_EXE_jvide-daemon"))
        .arg("serve")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .unwrap()
}

// Wait for the fixture to start, independent of machine speed.
async fn child_pid(file: &Path) -> u32 {
    timeout(Duration::from_secs(5), async {
        loop {
            if let Ok(text) = fs::read_to_string(file)
                && let Ok(pid) = text.trim().parse::<u32>()
            {
                return pid;
            }
            sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("fixture didn't start")
}

fn terminate(pid: u32) {
    assert!(
        std::process::Command::new("kill")
            .arg("-TERM")
            .arg(pid.to_string())
            .status()
            .unwrap()
            .success()
    );
}

#[tokio::test]
async fn stalled_lsp_does_not_delay_finder_or_truncate_queued_changes() {
    let dir = tempfile::tempdir().unwrap();
    let pid_file = dir.path().join("lsp.pid");
    let config = dir.path().join("config.json");
    fs::write(
        &config,
        json!({"languageServers": {"slow": {
            "filetypes":["slow"], "command":"/bin/sh",
            "args":["-c", "echo $$ > \"$1\"; exec sleep 12", "lsp", pid_file],
        }}})
        .to_string(),
    )
    .unwrap();

    let mut hub = hub();
    let mut input = hub.stdin.take().unwrap();
    let mut lines = BufReader::new(hub.stdout.take().unwrap()).lines();
    let uri = format!("file://{}/src.slow", dir.path().display());
    let initialize = json!({"type":"initialize","id":1,"root":dir.path(),"config_path":config});
    let open = json!({"type":"textDocument/didOpen","id":2,"uri":uri,"languageId":"slow","version":1,"text":"test"});
    let wire = format!(
        "+\t1\tsimplecc\n+\t2\tsimplefinder\nsimplecc\t1\t{initialize}\nsimplecc\t1\t{open}\n"
    );
    input.write_all(wire.as_bytes()).await.unwrap();
    let pid = child_pid(&pid_file).await;

    // didOpen is blocked waiting for the LSP initialization reply. A change
    // larger than the old 64 KiB pipe must not stop dispatch to other services.
    let change = json!({"type":"textDocument/didChange","id":3,"uri":uri,"version":2,"text":"x".repeat(128 * 1024)});
    let shutdown = json!({"type":"shutdown","id":4});
    let ping = json!({"type":"ping","id":5});
    let wire = format!("simplecc\t1\t{change}\nsimplecc\t1\t{shutdown}\nsimplefinder\t2\t{ping}\n");
    let reply = timeout(Duration::from_secs(2), async {
        input.write_all(wire.as_bytes()).await.unwrap();
        while let Some(line) = lines.next_line().await.unwrap() {
            if let Some(msg) = line.strip_prefix("simplefinder\t2\t") {
                return serde_json::from_str::<serde_json::Value>(msg).unwrap();
            }
        }
        panic!("hub closed before replying");
    })
    .await;
    terminate(pid);
    let pong = reply.expect("Finder was blocked by the LSP");
    assert_eq!(pong["type"], "pong");
    assert_eq!(pong["id"], 5);

    // Releasing the stalled server lets SimpleCC finish its queued requests.
    timeout(Duration::from_secs(5), async {
        while let Some(line) = lines.next_line().await.unwrap() {
            assert!(!line.contains("invalid request"), "{line}");
            if let Some(msg) = line.strip_prefix("simplecc\t1\t") {
                let event: serde_json::Value = serde_json::from_str(msg).unwrap();
                if event["type"] == "shutdown" && event["id"] == 4 {
                    return;
                }
            }
        }
        panic!("missing SimpleCC shutdown");
    })
    .await
    .unwrap();
    drop(input);
    assert!(
        timeout(Duration::from_secs(5), hub.wait())
            .await
            .unwrap()
            .unwrap()
            .success()
    );
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn sigterm_with_stdin_open_cancels_running_hook() {
    let dir = tempfile::tempdir().unwrap();
    let plugin = dir.path().join("plug");
    fs::create_dir(&plugin).unwrap();
    let mut hub = hub();
    // Keep stdin separate: Child::wait would otherwise trigger normal EOF.
    let mut input = hub.stdin.take().unwrap();
    let hook = json!({"type":"post_hook", "id":1, "name":"sample", "dir":plugin,
                      "cmd":"echo $$ > hook.pid; exec sleep 12"});
    input
        .write_all(format!("+\t1\tsimpleplug\nsimpleplug\t1\t{hook}\n").as_bytes())
        .await
        .unwrap();
    let pid = child_pid(&plugin.join("hook.pid")).await;
    input.write_all(b"-\t1\tsimpleplug\n").await.unwrap();
    terminate(hub.id().unwrap());
    let status = timeout(Duration::from_secs(6), hub.wait())
        .await
        .expect("hub hung on SIGTERM")
        .unwrap();

    // Hook children have their own process group. SIGTERM cannot reach them
    // directly. The hub must drop their owners before leaving the runtime.
    assert_stopped(pid).await;
    assert!(status.success(), "{status}");
}

#[cfg(target_os = "linux")]
#[tokio::test]
async fn cancelled_git_session_drops_its_index_workers() {
    let dir = tempfile::tempdir().unwrap();
    let pid_file = dir.path().join("git.pid");
    let request = json!({
        "type":"file_op", "id":1, "path":".", "cwd":".", "file":"sample", "op":"add",
        "exec":["/bin/sh", "-c", "echo $$ > \"$1\"; exec sleep 12", "git", pid_file],
    });
    // Reproduce the hub's forced cancellation after EOF while a remote
    // mutation is still running. The shared runtime itself stays active.
    let input = std::io::Cursor::new(format!("{request}\n").into_bytes());
    let service = tokio::spawn(simplegit::serve(input, tokio::io::sink()));
    let pid = child_pid(&pid_file).await;
    service.abort();
    assert!(service.await.unwrap_err().is_cancelled());
    assert_stopped(pid).await;
}

#[cfg(target_os = "linux")]
async fn assert_stopped(pid: u32) {
    let stopped = timeout(Duration::from_secs(1), async {
        while let Ok(stat) = fs::read_to_string(format!("/proc/{pid}/stat")) {
            // A container's init may leave zombies around indefinitely.
            if matches!(
                stat.rsplit_once(") ")
                    .and_then(|(_, rest)| rest.chars().next()),
                Some('Z' | 'X')
            ) {
                return;
            }
            sleep(Duration::from_millis(10)).await;
        }
    })
    .await;
    if stopped.is_err() {
        terminate(pid);
        panic!("child {pid} outlived its session");
    }
}
