#!/usr/bin/env python3
"""Hold real SGR drags at the edge of plain Vim in a private PTY."""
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
from contextlib import contextmanager
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VIM = os.getenv("VIM9_TEST_VIM") or shutil.which("vim")
WATCH = r"""
set nonumber norelativenumber signcolumn=no showtabline=2 laststatus=2 cmdheight=1
let g:samples = 0
let g:wrapped = {}
function! Watch(timer) abort
  let g:samples += 1
  let pos = screenpos(win_getid(), line('.'), col('.'))
  if mode() ==# 'v' && line('.') == 79 && strlen(getline('.')) > &columns
    let g:wrapped[col('.')] = pos.row
  endif
  let s = {'seq':g:samples, 'mode':mode(1), 'anchor':[line('v'), col('v')],
        \ 'line':line('.'), 'col':col('.'), 'row':pos.row, 'left':win_screenpos(0)[1],
        \ 'top':line('w0'), 'off':&scrolloff, 'modified':&modified, 'error':v:errmsg,
        \ 'drag':maparg('<LeftDrag>', 'n'), 'release':maparg('<LeftRelease>', 'x'),
        \ 'watching':exists('#jvide_terminal_drag#KeyInputPre'),
        \ 'wrapped':g:wrapped, 'yank':getreg('z'), 'windows':winnr('$'), 'popups':len(popup_list())}
  call writefile([json_encode(s)], 'state.tmp')
  call rename('state.tmp', 'state.json')
endfunction
autocmd VimEnter * call timer_start(25, function('Watch'), {'repeat': -1})
"""


class Drag(unittest.TestCase):
    @contextmanager
    def editor(self, host, local="", lines=None, **options):
        with tempfile.TemporaryDirectory(prefix="jvide-drag-") as directory:
            home = Path(directory)
            self.state = home / "state.json"
            self.source = lines or [f"{i:03d} aaa中文bbbbb\tend" for i in range(1, 201)]
            (home / "text").write_text("\n".join(self.source) + "\n")
            (home / ".vimrc.local").write_text(WATCH + local + "\n")
            env = dict(PATH=os.environ["PATH"], HOME=directory, LANG="C.UTF-8", TERM="xterm-256color",
                       TERM_PROGRAM=host, JTERM_VIM9_AUTO_GUI="0", VIMRC_SKIP_PLUGINS="1",
                       VIMRC_SKIP_UPDATE_CHECK="1")
            env.update(options)
            self.fd, slave = pty.openpty()
            self.tail = b""
            try:
                fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 20, 80, 0, 0))
                argv = [VIM, "-Nu", ROOT / ".vimrc", "-i", "NONE", "-n", "--cmd",
                        "set t_u7= t_RV= t_RF= t_RB=", "text"]
                with subprocess.Popen(argv, env=env, cwd=home, stdin=slave, stdout=slave, stderr=slave) as vim:
                    os.close(slave)
                    slave = None
                    try:
                        yield self.wait(lambda s: s["mode"] == "n")
                    finally:
                        if vim.poll() is None:
                            vim.kill()
            finally:
                os.close(self.fd)
                if slave is not None:
                    os.close(slave)

    def pump(self, seconds):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if select.select([self.fd], [], [], max(0, end - time.monotonic()))[0]:
                self.tail = (self.tail + os.read(self.fd, 65536))[-500:]

    def wait(self, predicate):
        deadline = time.monotonic() + 10
        last = {}
        while time.monotonic() < deadline:
            self.pump(.02)
            try:
                last = json.loads(self.state.read_text())
            except FileNotFoundError:
                # Vim's rename can briefly remove the previous sample.
                continue
            self.assertFalse(last["error"], last)
            if predicate(last):
                return last
        self.fail(f"last observation {last}, PTY ending {self.tail!r}")

    def send(self, text):
        os.write(self.fd, text.encode())

    def mouse(self, action, row, column=12):
        code = {"down": 0, "drag": 32, "up": 0}[action]
        self.send(f"\x1b[<{code};{column};{row}{'m' if action == 'up' else 'M'}")

    def begin(self):
        self.send("70Gzz")
        state = self.wait(lambda s: s["line"] == 70 and s["row"] == 10)
        self.x = state["left"] + 11
        self.mouse("down", 10, self.x)
        self.wait(lambda s: s["mode"] == "n" and s["line"] == 70 and s["col"] == 14)

    def steady(self):
        # Observe live Vim samples on both sides of the dwell threshold.
        seq = self.wait(lambda _: True)["seq"]
        before = self.wait(lambda s: s["seq"] >= seq + 3)
        self.pump(.44)
        after = self.wait(lambda s: s["seq"] > before["seq"])
        keys = ("mode", "anchor", "line", "col", "row", "top", "off", "modified")
        self.assertEqual([before[k] for k in keys], [after[k] for k in keys])
        return after

    def test_bottom_dwell_keeps_cjk_column_across_blank_lines_and_release(self):
        lines = [f"{i:03d} aaa中文bbbbb\tend" for i in range(1, 201)]
        lines[77:80] = ["", "xy", ""]
        with self.editor("Forge-kitty", lines=lines):
            self.begin()
            self.mouse("drag", 18)
            self.wait(lambda s: s["mode"] == "v" and s["line"] >= 82)
            self.mouse("up", 18)
            end = self.steady()
            self.assertEqual((end["mode"], end["anchor"], end["col"], end["row"]), ("v", [70, 14], 14, 18))
            self.assertEqual((end["off"], end["modified"]), (5, 0))
            self.send('"zy')
            copied = self.wait(lambda s: s["mode"] == "n" and s["yank"])
            last = end["line"] - 1
            self.assertEqual(copied["yank"], "\n".join([lines[69][9:], *lines[70:last], lines[last][:10]]))

    def test_top_dwell_return_to_body_and_keyboard_takeover(self):
        with self.editor("Anvil"):
            self.begin()
            self.mouse("drag", 2)
            head = self.wait(lambda s: s["mode"] == "v" and s["line"] <= 59)
            self.assertEqual((head["anchor"], head["row"], head["col"]), ([70, 14], 2, 14))
            self.mouse("drag", 10)
            self.assertEqual(self.steady()["row"], 10)
            self.mouse("drag", 20)
            self.wait(lambda s: s["line"] >= 81)
            self.send("k")
            self.assertEqual(self.steady()["mode"], "v")
            self.mouse("up", 20)

    def test_pending_count_and_prefix_take_over_without_moving_the_selection(self):
        # A short mapping timeout leaves a bare g awaiting its motion,
        # with no pending mapping to signal the partially typed command.
        local = "if exists('##KeyInputPre') | set timeoutlen=1 ttimeout ttimeoutlen=80 | endif"
        with self.editor("Ember", local=local):
            for prefix, distance in (("3", 3), ("g", 1)):
                with self.subTest(prefix=prefix):
                    self.begin()
                    self.mouse("drag", 18)
                    self.wait(lambda s: s["mode"] == "v" and s["line"] >= 82)
                    self.send(prefix)
                    paused = self.steady()
                    self.assertFalse(paused["watching"])
                    self.send("k")
                    moved = self.wait(lambda s: s["line"] == paused["line"] - distance)
                    self.assertEqual((moved["mode"], moved["anchor"]), ("v", [70, 14]))
                    self.mouse("up", 18)
                    self.send("\x1b")
                    self.wait(lambda s: s["mode"] == "n")

    def test_wrapped_rows_keep_cursor_visible_and_stop_at_eof(self):
        lines = [f"{i:03d} aaa中文bbbbb\tend" for i in range(1, 84)]
        lines[78] = "x" * 180
        profile = Path(os.getenv("JTERM_CORE_ROOT", ROOT.parent / "jterm_core"))
        profile /= "crates/jterm_runtime/terminfo/jterm-256color.bin"
        env = {"TERM": "jterm-256color", "TERMINFO": "hex:" + profile.read_bytes().hex()} if profile.is_file() else {}
        with self.editor("aether-kitty", lines=lines, **env):
            self.begin()
            self.mouse("drag", 18)
            self.wait(lambda s: s["line"] == len(lines))
            end = self.steady()
            self.assertEqual((end["mode"], end["anchor"], end["col"]), ("v", [70, 14], 14))
            self.assertIn("92", end["wrapped"])
            self.assertTrue(all(2 <= row <= 18 for row in end["wrapped"].values()), end)
            self.mouse("up", 18)

    def test_popup_split_and_short_drag_keep_native_behavior(self):
        with self.editor("FROST"):
            self.begin()
            self.send("\x1b[<32;12;18M\x1b[<0;12;18m")
            self.assertEqual(self.steady()["line"], 78)
            self.send("\x1b:call popup_create('notice', {'line': 4, 'col': 52})\r")
            self.wait(lambda s: s["popups"] > 0)
            self.begin()
            self.mouse("drag", 18)
            self.assertEqual(self.steady()["line"], 78)
            self.mouse("up", 18)
            self.send("\x1b:call popup_clear() | vsplit\r")
            self.wait(lambda s: s["windows"] == 2)
            self.begin()
            self.mouse("drag", 18, self.x)
            self.assertEqual(self.steady()["line"], 78)
            self.mouse("up", 18, self.x)

    def test_user_maps_disabled_mouse_and_foreign_sessions(self):
        for host, local, env in [
            ("ember", "xnoremap <LeftRelease> <Nop>", {}),
            ("forge", "let g:jvide_terminal_drag = 0", {}),
            ("frost", "let g:jvide_terminal_mouse = 0", {}),
            ("aether", "set mouse=", {}), ("anvil", "", {"TMUX": "fixture"}),
            ("unrelated", "", {}),
        ]:
            with self.subTest(host=host), self.editor(host, local, **env) as state:
                self.assertFalse(state["drag"], state)
                self.assertEqual(state["release"], "<Nop>" if host == "ember" else "")


if __name__ == "__main__":
    unittest.main()
