#!/usr/bin/env python3
r"""Exercise JVide's host picker between two real terminal windows.

    python3 -B test/terminal_cross.py --output /tmp/jvide-matrix
    python3 -B test/terminal_cross.py --output /tmp/jvide-pair \
        --route ember:anvil --binary ember=/path/to/ember --binary anvil=/path/to/anvil

By default test all twenty directed pairs using binaries on PATH. Each pair
gets a new private home, D-Bus and headless Sway. Requires the dependencies
of terminal_native.py --terminal-light --wayland and Linux /proc. A custom
--launcher must exec the given binary (e.g. after setting library paths).
The guest receives the exact command read from Vim's unnamed register.
With --clipboard, require wl-copy and wl-paste on PATH and replay the verified
Wayland clipboard text via wtype. Use --paste to test Ctrl-Shift-V instead.
For physical key handling, pass --keyboard /path/to/native-keyboard from
jterm_core/crates/jterm_gtk_view/tests/build-wayland-fixtures.sh.
"""
import argparse
import contextlib
import functools
import hashlib
import itertools
import json
import os
from pathlib import Path
import select
import shlex
import shutil
import signal
import subprocess
import time
import traceback

import terminal_native as native

HOSTS = native.HOSTS


def snapshot(state):
    return {k: state[k] for k in ("win", "buf", "file", "path", "line", "column", "text", "modified", "readonly",
                                  "tick", "contents", "cwd", "mode", "windows", "first")}


class CrossWindow(native.WaylandWindow):
    def __init__(self, args, out, env, *, target, commands, result, transfer):
        super().__init__(args, out, env)
        self.target = target
        self.commands = commands
        self.transfer = transfer
        self.result = result
        result["checks"] = self.checks
        native.configure_host(out, target, terminal=True, theme="dark")
        for host, command in commands.items():
            if host != self.host:
                (out / "bin" / host).symlink_to(command)
        if transfer.clipboard:
            for tool in ("wl-copy", "wl-paste"):
                (out / "bin" / tool).symlink_to(Path(shutil.which(tool)).resolve(strict=True))
        self.source_state = self.state
        self.guest_state = self.project / "guest.json"
        env["TEST_CROSS"] = target
        env["LP_NUM_THREADS"] = "2"
        with (out / "home/.vimrc.local").open("a") as vimrc:
            vimrc.write("""
if tolower($TERM_PROGRAM) =~# '^' .. $TEST_CROSS
  let $TEST_STATE = $TEST_ROOT .. '/guest.json'
  autocmd SwapExists * call writefile([expand('<afile>:p')], $TEST_STATE .. '.swap')
endif
""")
        self.cart = self.project / "src/茶铺 订单/cart.py"
        self.cart.parent.mkdir(parents=True)
        self.cart.write_text(native.UI_SOURCE)
        # Each host exercises both destinations over its four outgoing routes.
        file_dir = (HOSTS.index(target) - HOSTS.index(self.host)) % len(HOSTS) in (1, 3)
        self.test = (self.cart.parent if file_dir else self.project) / "check.py"
        self.test.write_text(native.UI_TESTS)

    def run(self, binary):
        with contextlib.ExitStack() as self.cleanup:
            workspace = Path(self.env["JTERM_WORKSPACE_STATE_DIR"])
            self.cleanup.callback(native.stop_lease_owner, workspace / "run/host.lock", workspace,
                                  self.result["binaries"][self.target]["path"])
            super().run(binary, self.commands[self.host])

    def close_guest(self, handle, wid):
        # A live guest can restart the session host after its lease is removed.
        # Wait for this exact process to exit, even after a failed assertion.
        if not select.select([handle], [], [], 0)[0]:
            with contextlib.suppress(OSError, subprocess.SubprocessError, json.JSONDecodeError):
                self.sway(f"[con_id={wid}]", "kill")
        for sig in (signal.SIGTERM, signal.SIGKILL):
            if select.select([handle], [], [], 5)[0]:
                return
            with contextlib.suppress(ProcessLookupError):
                signal.pidfd_send_signal(handle.fileno(), sig)
        assert select.select([handle], [], [], 5)[0], "guest process failed to exit"

    def verify_window(self, host, pid):
        binary = self.result["binaries"][host]["path"]
        proc = Path("/proc", str(pid))
        handle = self.cleanup.enter_context(os.fdopen(os.pidfd_open(pid), "rb", buffering=0))
        assert (proc / "exe").samefile(binary), (pid, binary)
        if host == self.target:
            assert os.fsencode(f"TEST_ROOT={self.project}") in (proc / "environ").read_bytes().split(b"\0")
            self.cleanup.callback(self.close_guest, handle, self.window)
        self.checks.append(f"{host} window belongs to expected binary")

    def windows(self):
        def visit(node):
            if node.get("visible") and node.get("app_id") and node.get("pid"):
                yield {k: node[k] for k in ("id", "pid", "app_id", "name", "focused", "rect")}
            for child in node.get("nodes", []) + node.get("floating_nodes", []):
                yield from visit(child)

        return list(visit(self.sway("-t", "get_tree")))

    def capture(self, name):
        time.sleep(1.5)  # Software rendering may lag several frames behind the PTY.
        subprocess.run(["grim", str(self.out / f"{name}.png")], env=self.env, timeout=8, check=True)

    def send(self, line):
        self.type(line)
        self.key("Return")

    def shell(self, host, folder, stage):
        marker = folder / f".{host}-{stage}"
        self.send(f"echo $$ > {marker.name}")
        self.wait(f"{host} {stage} shell in expected directory",
                  lambda _: marker.exists() and marker.read_text().strip().isdigit(), 35)
        return int(marker.read_text().strip())

    def open_location(self):
        # Only send the command validated in choose(), without a trailing
        # newline. The user still has to press Return in the receiving shell.
        command = self.result["location"]
        swap = Path(str(self.guest_state) + ".swap")
        if self.transfer.paste:
            # A Wayland client can register its clipboard device after
            # receiving initial focus. Return to the source and back so
            # the compositor offers the existing selection to the guest.
            self.sway(f"[con_id={self.source_window}]", "focus")
            self.wait("source refocused before paste", lambda _:
                      self.observe(self.source_state).get("focus") == 1, 25)
        self.focus()
        if self.transfer.clipboard:
            self.wait("guest shell focused before clipboard transfer", lambda _:
                      self.observe(self.source_state).get("focus") == -1
                      and any(w["id"] == self.window and w["focused"] for w in self.windows()), 25)
            contents = subprocess.check_output(["wl-paste", "--no-newline"], env=self.env, timeout=6)
            assert contents == command.encode(), contents
            command = contents.decode()
            self.checks.append("Wayland clipboard matches Vim register byte-for-byte")
        if self.transfer.paste:
            # Clipboard reads are asynchronous. Keep the shell focused and
            # the selection untouched until the host can deliver its text.
            time.sleep(0.8)
            if self.transfer.keyboard:
                # evdev KEY_V, with a standard US keymap.
                subprocess.run([self.transfer.keyboard, "47", "ctrl-shift"],
                               env=self.env, check=True, timeout=8)
            else:
                self.key("ctrl+shift+v")
            time.sleep(3)
            assert not swap.exists() and not self.guest_state.exists(), "paste executed before Return"
        else:
            subprocess.run(["wtype", "-s", "70", "-d", "15", command],
                           env=self.env, timeout=20, check=True)
        self.key("Return")
        # The original editor owns the swap. Observe the real conflict and
        # choose Open Read-Only; never remove the swap or suppress E325.
        self.wait("guest warned about active source swap", lambda _: swap.exists()
                  and swap.read_text().rstrip("\n") == str(self.cart), 45)
        if self.transfer.paste:
            self.checks.append("guest launched copied command via Ctrl-Shift-V and Return")
        self.type("o")
        opened = self.wait("guest opened source location read-only at 4:5", lambda s:
                           s.get("path") == str(self.cart) and (s["line"], s["column"]) == (4, 5)
                           and s["readonly"], 45)
        assert not opened["modified"] and opened["cwd"] == str(self.test.parent)
        assert opened["contents"] == hashlib.sha256(native.UI_SOURCE.removesuffix("\n").encode()).hexdigest()
        self.result["disk_source"] = snapshot(opened)
        self.wait_for_title("JVide · cart.py")
        self.capture("02-location")

    def edit(self, host, pid, path, line, note, theme):
        folder = self.project if host == self.host else path.parent
        if host == "aether":
            self.wait_for_aether_shell(pid, folder)
        time.sleep(1.5)
        shell = self.shell(host, folder, "before")
        if host == self.host:
            self.send(f"jvide '{path.relative_to(folder)}:{line}:5'")
        else:
            self.open_location()
            self.send(f":edit +call\\ cursor({line},5) {path.name}")
        initial = self.wait(f"{host} opened {path.name} at {line}:5", lambda s:
                            s.get("file") == path.name and (s["line"], s["column"]) == (line, 5), 45)
        term = initial["terminal"]
        assert term["background"] == term["host_background"] == theme, term
        assert term["host"].lower() == host and term["tui"] and term["title_sync"], term
        assert term["auto_gui"] == "0" and term["focus"], term
        assert not term["bridge"] and not initial["connected"] and initial["cwd"] == str(folder), initial
        self.checks.append(f"{host} {theme} TUI without IDE bridge")
        self.wait_for_title(f"JVide · {path.name}")
        self.type("A  # " + note)
        self.key("Escape")
        if host == self.host:
            self.type("5|")
        dirty = self.wait(f"{host} unsaved edit", lambda s:
                          s.get("modified") and note in s["text"] and s["mode"] == "n"
                          and (host != self.host or s["column"] == 5))
        self.wait_for_title(f"JVide [+] · {path.name}")
        self.result[host] = {"pid": pid, "shell": shell, "terminal": term, "dirty": snapshot(dirty)}
        return dirty

    def choose(self, host, dest, file_dir=False):
        self.type(" vT")
        menu = self.wait(f"picker on current {host}", lambda s:
                         host in s.get("chosen", "").lower() and "当前" in s["chosen"] and "项目根目录" in s["hosts"])
        rows = menu["host_rows"]
        assert len(rows) == len(HOSTS), rows
        for name, row in zip(HOSTS, rows):
            assert name in row.lower() and ("当前" in row) == (name == host), rows
            if name in self.commands:
                assert "PATH" in row or "本地" in row, rows
        if host == self.host:
            self.type("y")
            expected = f"jvide --tui --at 4:5 -- {shlex.quote(str(self.cart))}"
            copied = self.wait("copied source location without closing picker", lambda s:
                               s.get("register") == expected and s["chosen"] == menu["chosen"])
            self.result["location"] = copied["register"]
        self.type(str(HOSTS.index(dest) + 1))
        if file_dir:
            self.key("Tab")
        label = self.cart.parent.name if file_dir else "项目根目录"
        chosen = self.wait(f"selected {dest} in {label}", lambda s:
                           dest in s.get("chosen", "").lower() and label in s["hosts"])
        self.result[host].update(rows=rows, heading=chosen["hosts"], selection=chosen["chosen"])

    def restore(self, host, state, wid, dirty):
        self.window, self.state = wid, state
        self.focus()
        restored = self.wait(f"{host} refocus preserves unsaved buffer, cursor and viewport", lambda s:
                             s.get("focus") == 1 and not s["hosts"] and snapshot(s) == snapshot(dirty)
                             and s["terminal"]["background"] == dirty["terminal"]["background"], 25)
        self.wait_for_title(f'JVide [+] · {dirty["file"]}')
        return snapshot(restored)

    def quit_editor(self, host, folder, original):
        self.send(":qa!")
        self.wait(f"{host} editor exited", lambda _: Path(str(self.state) + ".exit").exists(), 20)
        self.wait_for_title(None)
        returned = self.shell(host, folder, "after")
        self.result[host]["returned_shell"] = returned
        assert original == returned, (original, returned)
        self.checks.append(f"{host} returned to same shell PID")

    def ordinary_shell(self):
        source = self.source_window = self.window
        self.verify_window(self.host, self.pid)
        left = self.edit(self.host, self.pid, self.cart, 4, "商品明细", "light")
        self.choose(self.host, self.target, self.test.parent != self.project)
        self.capture("01-picker")
        self.key("Return")
        self.wait("two visible host windows", lambda _: len(self.windows()) == 2, 55)
        second = next(node for node in self.windows() if node["id"] != source)
        guest = second["id"]
        self.window, self.state = guest, self.guest_state
        self.verify_window(self.target, second["pid"])
        self.focus()
        self.wait("source lost focus to guest", lambda _: self.observe(self.source_state).get("focus") == -1)
        right = self.edit(self.target, second["pid"], self.test, 8, "数量与金额", "dark")
        assert left["terminal"]["pid"] != right["terminal"]["pid"]
        parent = self.result[self.host]["shell"]
        child = self.result[self.target]["shell"]
        assert parent != child
        titles = {source: "JVide [+] · cart.py", guest: "JVide [+] · check.py"}
        pair = self.windows()
        assert len(pair) == 2 and all(titles[node["id"]] in node["name"] for node in pair), pair
        self.result["windows"] = pair
        self.checks.append("independent editor processes and desktop titles")
        self.capture("03-both")
        self.choose(self.target, self.host)
        self.capture("04-reverse")
        self.key("Escape")
        self.wait("cancel preserves guest edit", lambda s: not s["hosts"] and snapshot(s) == snapshot(right))
        self.result["refocused"] = self.restore(self.host, self.source_state, source, left)
        self.wait("guest lost focus", lambda _: self.observe(self.guest_state).get("focus") == -1)
        self.restore(self.target, self.guest_state, guest, right)
        self.wait("source lost focus", lambda _: self.observe(self.source_state).get("focus") == -1)
        self.quit_editor(self.target, self.test.parent, child)
        if self.target == "aether":
            # Aether keeps the workspace open after the last PTY exits.
            self.key("ctrl+d")
            time.sleep(1)
            self.sway(f"[con_id={guest}]", "kill")
        else:
            self.send("exit")
        self.wait("guest window closed", lambda _: [node["id"] for node in self.windows()] == [source], 30)
        self.result["returned"] = self.restore(self.host, self.source_state, source, left)
        self.capture("05-return")
        self.quit_editor(self.host, self.project, parent)
        assert self.cart.read_text() == native.UI_SOURCE and self.test.read_text() == native.UI_TESTS
        self.checks.append("both files unchanged on disk")


def write_result(folder, result):
    path = folder / "result.json"
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n")
    temp.replace(path)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--binary", action="append", default=[], metavar="HOST=FILE")
    parser.add_argument("--launcher", action="append", default=[], metavar="HOST=FILE")
    parser.add_argument("--route", action="append", default=[], metavar="SOURCE:TARGET")
    parser.add_argument("--clipboard", action="store_true", help="verify Wayland clipboard and replay with wtype")
    parser.add_argument("--paste", action="store_true", help="verify Wayland clipboard and paste with Ctrl-Shift-V")
    parser.add_argument("--keyboard", type=Path, help="use native-keyboard for the --paste shortcut")
    args = parser.parse_args()
    if args.keyboard:
        if not args.paste or not args.keyboard.is_file() or not os.access(args.keyboard, os.X_OK):
            parser.error("--keyboard requires --paste and an executable native-keyboard")
        args.keyboard = args.keyboard.resolve()
    if args.paste:
        args.clipboard = True
    if args.clipboard and not all(shutil.which(name) for name in ("wl-copy", "wl-paste")):
        parser.error("--clipboard requires wl-copy and wl-paste on PATH")
    if not __debug__:
        parser.error("Assertions must be enabled")

    def paths(items):
        picked = {}
        for item in items:
            host, _, path = item.partition("=")
            if host not in HOSTS or host in picked or not Path(path).is_file() or not os.access(path, os.X_OK):
                parser.error(f"Expected a unique HOST=EXECUTABLE, got {item}")
            picked[host] = Path(path).resolve()
        return picked

    routes = []
    for route in args.route:
        source, _, target = route.partition(":")
        if source not in HOSTS or target not in HOSTS or source == target or (source, target) in routes:
            parser.error(f"Invalid or duplicate route {route}")
        routes.append((source, target))
    routes = routes or list(itertools.permutations(HOSTS, 2))
    binaries, launchers = paths(args.binary), paths(args.launcher)
    commands, details = {}, {}
    for host in HOSTS:
        if host not in binaries and not any(host in pair for pair in routes):
            continue
        local = native.ROOT / "target/terminals" / host / "current" / host
        installed = local if os.access(local, os.X_OK) else shutil.which(host)
        binary = binaries.get(host, installed)
        if not binary:
            parser.error(f"Supply --binary {host}=FILE")
        binary = Path(binary).resolve(strict=True)
        commands[host] = launchers.get(host, binary)
        if os.access(local, os.X_OK) and not local.samefile(commands[host]):
            parser.error(f"{local} takes precedence over {commands[host]} in JVide")
        digest = hashlib.sha256()
        with binary.open("rb") as stream:
            while block := stream.read(1024 * 1024):
                digest.update(block)
        details[host] = {"path": str(binary), "sha256": digest.hexdigest()}

    out = args.output.resolve()
    out.mkdir(mode=0o700, parents=True)
    summary = {"binaries": details, "passed": [], "failed": []}
    for source, target in routes:
        name = f"{source}-{target}"
        print("Testing", name, flush=True)
        folder = out / name
        start = time.monotonic()
        result = {"route": [source, target], "binaries": {h: details[h] for h in (source, target)},
                  "display": "private headless Sway", "clipboard": args.clipboard,
                  "transport": "wl-paste → wtype" if args.clipboard else "Vim register → wtype"}
        if args.paste:
            result["transport"] = "Ctrl-Shift-V via " + ("native-keyboard" if args.keyboard else "wtype")
        try:
            options = native.prepare([source, "--terminal", "--terminal-light", "--wayland",
                                      "--binary", details[source]["path"],
                                      "--output", str(folder)])
            factory = functools.partial(CrossWindow, target=target, commands=commands, result=result,
                                        transfer=args)
            native.run_wayland(*options, window_factory=factory, size=(2080, 960))
        except Exception as error:
            traceback.print_exc()
            result["error"] = repr(error)
            summary["failed"].append(name)
        else:
            summary["passed"].append(name)
        result["seconds"] = round(time.monotonic() - start, 2)
        print("FAIL" if "error" in result else "PASS", name, result["seconds"], "s", flush=True)
        write_result(folder, result)
        write_result(out, summary)
    return bool(summary["failed"])


if __name__ == "__main__":
    # Unwind private display and session cleanup on a CI timeout too.
    def terminate(signum, frame):
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, terminate)
    raise SystemExit(main())
