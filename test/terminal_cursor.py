#!/usr/bin/env python3
"""Check plain Vim cursor sequences in a private PTY, without the IDE bridge."""
import errno
import fcntl
import json
import os
import pty
import select
import shutil
import struct
import subprocess
import tempfile
import termios
import time
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
VIM = os.getenv("VIM9_TEST_VIM") or shutil.which("vim")
CAPS = "[&t_ti, &t_te, &t_TI, &t_TE, &t_SI, &t_SR, &t_EI, &ttymouse]"
ENTER, LEAVE = b"\x1b[?1049h", b"\x1b[?1049l"
BLOCK, BAR, UNDERLINE = b"\x1b[2 q", b"\x1b[5 q", b"\x1b[4 q"


def read_until(master, marker=None):
    deadline = time.monotonic() + 12
    data = bytearray()
    while marker is None or marker not in data:
        if not select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
            raise AssertionError(f"Timeout waiting for {marker!r}, output ended with {data[-250:]!r}")
        try:
            chunk = os.read(master, 65536)
        except OSError as error:
            if error.errno != errno.EIO:
                raise
            chunk = b""
        if not chunk:
            if marker is not None:
                raise AssertionError(f"Missing {marker!r} before Vim exited, output {data[-250:]!r}")
            break
        data.extend(chunk)
    return bytes(data)


class TerminalCursor(unittest.TestCase):
    def launch(self, host, before="", steps=(), **overrides):
        with tempfile.TemporaryDirectory(prefix="jvide-cursor-") as directory:
            home = Path(directory)
            env = dict(PATH=os.environ["PATH"], HOME=directory, LANG="C.UTF-8",
                       TERM="xterm-256color", TERM_PROGRAM=host, VIMRC_SKIP_PLUGINS="1",
                       VIMRC_SKIP_UPDATE_CHECK="1")
            env.update(overrides)
            (home / ".vimrc.before").write_text(f"{before}\nlet g:initial = {CAPS}\n")
            snapshot = f"call writefile([json_encode([g:initial, {CAPS}])], 'caps.json')"
            # A bare PTY never answers Vim's position, version or color
            # probes. Avoid pending replies during :! and :qa!, keeping the
            # actual terminal entry, cursor, mouse and exit codes intact.
            argv = [VIM, "-Nu", str(ROOT / ".vimrc"), "-i", "NONE", "-n",
                    "--cmd", "set t_u7= t_RV= t_RF= t_RB=", "+" + snapshot]
            if not steps:
                argv += ["+qa!"]
            master, slave = pty.openpty()
            try:
                fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 0, 0))
                with subprocess.Popen(argv, env=env, cwd=home, stdin=slave, stdout=slave, stderr=slave) as vim:
                    os.close(slave)
                    slave = None
                    try:
                        output = b""
                        for keys, marker in steps:
                            if keys:
                                os.write(master, keys)
                            output += read_until(master, marker)
                        if steps:
                            os.write(master, b":qa!\r")
                        output += read_until(master)
                        self.assertEqual(vim.wait(timeout=5), 0, output[-500:])
                    finally:
                        if vim.poll() is None:
                            vim.kill()
            finally:
                os.close(master)
                if slave is not None:
                    os.close(slave)
            original, configured = json.loads((home / "caps.json").read_text())
            return original, configured, output

    def test_cursor_in_each_shell_and_restore_on_exit(self):
        steps = [(b"", BLOCK), (b"i", BAR), (b"\x1b", BLOCK), (b"R", UNDERLINE), (b"\x1b", BLOCK)]
        for host in ("Anvil", "Forge-kitty", "ember", "FROST", "aether-kitty"):
            with self.subTest(host=host):
                original, configured, output = self.launch(host, steps=steps)
                self.assertEqual(configured[0], original[0] + BLOCK.decode())
                self.assertEqual(configured[1:4], original[1:4])
                self.assertEqual(configured[4:7], [BAR.decode(), UNDERLINE.decode(), BLOCK.decode()])
                # The primary screen owns its cursor. Even a reset after
                # leaving the alternate screen would overwrite that shape.
                self.assertLess(output.index(ENTER), output.index(BLOCK))
                self.assertGreater(output.rindex(LEAVE), output.rindex(BLOCK))
                self.assertNotRegex(output.split(LEAVE)[-1], rb"\x1b\[[0-9]* q")

    def test_reload_and_return_from_shell_command(self):
        steps = [(b"", BLOCK), (b":JVideReload\r:!true\r", LEAVE),
                 (b"\r", BLOCK), (b"i", BAR), (b"\x1b", BLOCK)]
        _, _, output = self.launch("forge", steps=steps)
        self.assertEqual(output.count(ENTER), 2)
        self.assertEqual(output.count(LEAVE), 2)
        self.assertNotIn(BLOCK + BLOCK, output)

    def test_jterm_profile_sgr_drag_and_user_preferences(self):
        core = Path(os.getenv("JTERM_CORE_ROOT", ROOT.parent / "jterm_core"))
        profile = core / "crates/jterm_runtime/terminfo/jterm-256color.bin"
        if not profile.is_file():
            self.skipTest("Set JTERM_CORE_ROOT to test Aether's shell terminfo")
        env = {"TERM": "jterm-256color", "TERMINFO": "hex:" + profile.read_bytes().hex()}
        setup = (b":set nonumber norelativenumber signcolumn=no showtabline=0"
                 b" | call setline(1, ['abcdef', 'ghijkl'])\r")
        drag = b"\x1b[<0;2;1M\x1b[<32;4;2M\x1b[<0;4;2m"
        steps = [(b"", BLOCK), (setup + drag + b'"zy:echo json_encode(getreg("z"))\r', b'"bcdef\\nghij"')]
        original, configured, output = self.launch("aether-kitty", steps=steps, **env)
        self.assertEqual(configured[1:4], original[1:4])
        self.assertEqual(configured[7], "sgr")
        self.assertIn(b"\x1b[?1006h", output)
        self.assertIn(b"\x1b[?1006l", output)
        self.assertIn(b"\x1b[?2004h", output)
        self.assertIn(b"\x1b[?2004l", output)
        for before in ["let g:jvide_terminal_mouse = 0", "set ttymouse=xterm2"]:
            with self.subTest(before=before):
                original, configured, _ = self.launch("aether-kitty", before, **env)
                self.assertEqual(configured[7], original[7])
        original, configured, _ = self.launch("aether", "let g:jvide_mode_cursor = 0", **env)
        self.assertEqual(configured[:7], original[:7])
        self.assertEqual(configured[7], "sgr")

    def test_existing_cursor_choices_and_unrelated_sessions_are_untouched(self):
        for before in ["let g:jvide_mode_cursor = 0", "set guicursor=", "set guicursor=a:ver25",
                       "let g:jterm_vim9_bridge_loaded = 1", "set t_te=",
                       r'let &t_ti ..= "\e[6 q"', r'let &t_SI = "\e[6 q"',
                       r'let &t_SR = "\e[3 q"', r'let &t_EI = "\e[1 q"']:
            with self.subTest(before=before):
                original, configured, _ = self.launch("anvil", before)
                self.assertEqual(configured, original)
        for host, env in [("other", {}), ("", {}), ("forge", {"TERM": "screen-256color"}),
                          ("frost", {"TMUX": "fixture"}),
                          ("aether", {"STY": "fixture"})]:
            with self.subTest(host=host, env=env):
                original, configured, _ = self.launch(host, **env)
                self.assertEqual(configured, original)


if __name__ == "__main__":
    unittest.main()
