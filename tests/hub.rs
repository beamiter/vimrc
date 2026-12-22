//! Exercise the public binary and real services together. Each service uses
//! the same request id; the outer session, never a request id, routes replies.
use serde_json::Value;
use std::io::Write;
use std::process::{Command, Stdio};

fn run(wire: &str) -> String {
    let mut child = Command::new(env!("CARGO_BIN_EXE_jvide-daemon"))
        .arg("serve")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .take()
        .unwrap()
        .write_all(wire.as_bytes())
        .unwrap();
    let output = child.wait_with_output().unwrap();
    assert!(output.status.success());
    String::from_utf8(output.stdout).unwrap()
}

#[test]
fn nine_services_respond_in_one_process_and_flush_on_eof() {
    let cases = [
        ("simpleline", "version", "version"),
        ("simplegit", "version", "version"),
        ("simplecc", "shutdown", "shutdown"),
        ("simplemarkdown", "ping", "pong"),
        ("simpletree", "ping", "pong"),
        ("simplefinder", "ping", "pong"),
        ("simpleplug", "ping", "pong"),
        ("simpletreesitter", "hello", "hello"),
    ];
    let mut wire = String::from("+\t9\tsimpleminimap\nsimpleminimap\t9\tP\t4\n");
    for (i, (name, request, _)) in cases.iter().enumerate() {
        let id = i + 1;
        wire += &format!(
            "+\t{id}\t{name}\n{name}\t{id}\t{{\"type\":\"{request}\",\"id\":4,\"client_protocol\":6}}\n"
        );
    }
    let output = run(&wire);
    let replies = output.lines().collect::<Vec<_>>();
    for (i, (name, _, expected)) in cases.iter().enumerate() {
        let id = i + 1;
        let prefix = format!("{name}\t{id}\t");
        let line = replies
            .iter()
            .find_map(|line| line.strip_prefix(&prefix))
            .expect(&output);
        let message = serde_json::from_str::<Value>(line).unwrap();
        assert_eq!(message["type"], *expected, "{name}: {line}");
        assert!(output.contains(&format!("-\t{id}\t{name}\n")));
    }
    assert!(output.contains("simpleminimap\t9\tPONG\t4\t"));
    assert_eq!(replies.iter().filter(|s| s.starts_with("-\t")).count(), 9);
}

#[test]
fn late_requests_and_closes_cannot_cross_a_restart() {
    let output = run("malformed\n+\t1\tsimpleminimap\n+\t2\tsimpleminimap\n\
        simpleminimap\t1\tP\t120\n-\t1\tsimpleminimap\n\
        simpleminimap\t2\tP\t121\n-\t2\tsimpleminimap\n");
    assert!(!output.contains("PONG\t120"));
    assert!(output.contains("simpleminimap\t2\tPONG\t121\t"));
    assert!(output.contains("-\t1\tsimpleminimap\n"));
    assert!(output.contains("-\t2\tsimpleminimap\n"));
}

#[test]
fn all_service_commands_are_linked() {
    for entry in std::fs::read_dir("crates").unwrap() {
        let name = entry.unwrap().file_name();
        if !name.to_string_lossy().starts_with("simple") {
            continue;
        }
        let output = Command::new(env!("CARGO_BIN_EXE_jvide-daemon"))
            .args([name.to_str().unwrap(), "--self-test"])
            .output()
            .unwrap();
        assert!(output.status.success(), "{name:?}: {output:?}");
    }
    assert!(
        Command::new(env!("CARGO_BIN_EXE_jvide-daemon"))
            .args(["simpleclipboard-client", "--version"])
            .output()
            .unwrap()
            .status
            .success()
    );
}
