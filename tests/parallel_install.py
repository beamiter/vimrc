#!/usr/bin/env python3
"""Five independent Vim instances bootstrapping the same local checkout."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
DAEMON = ROOT / "target/debug/simpleplug-daemon"


def request(data):
    reply = subprocess.run(
        [DAEMON], input=json.dumps(dict(data, id=1)) + "\n", text=True,
        capture_output=True, check=True, timeout=8,
    )
    return [json.loads(line) for line in reply.stdout.splitlines()]


def wait_for(condition):
    for _ in range(500):
        if condition():
            return
        time.sleep(0.02)
    raise AssertionError("timed out waiting for the shared install")


with tempfile.TemporaryDirectory(prefix="simpleplug parallel ") as directory:
    base = Path(directory)
    origin = base / "origin"
    checkout = base / "home" / "project"
    (origin / "plugin").mkdir(parents=True)
    (origin / "plugin" / "init.vim").write_text("let g:activated += 1\n")
    (origin / "hook.sh").write_text(
        'echo hook >> "$BATCH/hooks"\n'
        'while [ ! -e "$BATCH/release" ]; do sleep 0.1; done\n'
    )
    for args in [["init", "-q"], ["add", "."], ["commit", "-qm", "fixture"]]:
        subprocess.run(["git", "-c", "user.name=SimplePlug", "-c",
                        "user.email=test@example.invalid", *args], cwd=origin, check=True)
    clients = []
    try:
        for index in range(5):
            env = dict(os.environ, BATCH=directory, CLIENT=str(index), TOKIO_WORKER_THREADS="2")
            clients.append(subprocess.Popen(
                ["vim", "-Nu", "NONE", "-n", "-i", "NONE", "-es", "-S",
                 "tests/vim_parallel.vim"], cwd=ROOT, env=env,
            ))
        wait_for(lambda: len(list(base.glob("ready*"))) == 5)
        (base / "go").touch()
        wait_for(lambda: (base / "hooks").exists())
        # The checkout looks installed already, but the first hook is still
        # running. Other operations must neither interfere nor delete it.
        alias = base / "alias"
        alias.symlink_to(checkout, target_is_directory=True)
        hook = dict(type="post_hook", name="project", dir=str(alias), cmd="echo allowed")
        assert "checkout busy" in request(hook)[0]["output"]
        plugin = dict(name="project", url=str(origin), dir=str(checkout))
        assert "checkout busy" in request(dict(type="check", plugins=[plugin]))[0]["items"][0]["message"]
        clean = request(dict(type="clean", plugdir=str(checkout.parent), keep=[]))
        assert clean[-1]["removed"] == [] and "checkout busy" in clean[0]["message"]
        assert checkout.is_dir() and all(client.poll() is None for client in clients)
        (base / "release").touch()
        for client in clients:
            assert client.wait(timeout=20) == 0
        totals = [json.loads((base / f"result{i}").read_text()) for i in range(5)]
        assert sorted(totals) == [[0, 1, 1]] * 4 + [[1, 0, 1]], totals
        assert (base / "hooks").read_text().splitlines() == ["hook"]
        assert request(hook)[0]["ok"]
        # A planted sidecar can only deny the operation.
        (checkout.parent / ".simpleplug-lock.trap").symlink_to(base / "hooks")
        plugin["dir"] = str(checkout.parent / "trap")
        assert request(dict(type="install", plugins=[plugin]))[-1]["summary"]["errors"] == 1
        assert not Path(plugin["dir"]).exists()
        assert (base / "hooks").read_text().splitlines() == ["hook"]
    finally:
        (base / "release").touch()
        for client in clients:
            if client.poll() is None:
                client.terminate()
                client.wait(timeout=5)
print("parallel install: five Vims, one install, one hook, five activations")
