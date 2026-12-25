#!/usr/bin/env python3
"""Exercise terminal wheel input and sample Vim's real viewport in a PTY."""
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
DOWN, UP = "\x1b[<65;12;8M", "\x1b[<64;12;8M"
WATCH = r"""
let g:start = reltime()
let g:frames = []
function! Watch(timer) abort
  let ms = float2nr(reltimefloat(reltime(g:start)) * 1000.0)
  let view = [line('w0'), winsaveview().skipcol]
  if empty(g:frames) || g:frames[-1][1:] != view
    call add(g:frames, [ms] + view)
  endif
  let snap = {'ms': ms, 'frames': g:frames, 'top': view[0], 'bottom': line('w$'),
        \ 'cursor': line('.'), 'column': col('.'), 'text': strcharpart(getline('.'), 0, 20), 'modified': &modified,
        \ 'watching': exists('#jvide_terminal_scroll#KeyInputPre'),
        \ 'key_input': exists('##KeyInputPre'), 'held': get(g:, 'held', []),
        \ 'mode': mode(1), 'error': v:errmsg, 'turn': get(g:, 'turn', 0), 'margin': &scrolloff,
        \ 'other': winnr('$') == 1 ? 0 : getwininfo(win_getid(2))[0].topline,
        \ 'maps': [maparg('<ScrollWheelDown>', 'n'), maparg('<ScrollWheelUp>', 'n'),
        \          maparg('<ScrollWheelDown>', 'x'), maparg('<ScrollWheelDown>', 'i')]}
  call writefile([json_encode(snap)], 'state.tmp', 'S')
  call rename('state.tmp', 'state.json')
endfunction
autocmd VimEnter * call timer_start(8, function('Watch'), {'repeat': -1})
"""


class TerminalScroll(unittest.TestCase):
    @contextmanager
    def session(self, before="", local="", **environment):
        with tempfile.TemporaryDirectory(prefix="jvide-scroll-") as directory:
            home = Path(directory)
            self.state = home / "state.json"
            (home / ".vimrc.before").write_text(before + "\n")
            (home / ".vimrc.local").write_text(local + "\n" + WATCH)
            (home / "text").write_text("".join(f"行 {i}\n" for i in range(1, 181)))
            env = dict(PATH=os.environ["PATH"], HOME=directory, LANG="C.UTF-8",
                       TERM="xterm-256color", TERM_PROGRAM="forge-kitty",
                       VIMRC_SKIP_PLUGINS="1", VIMRC_SKIP_UPDATE_CHECK="1")
            env.update(environment)
            self.output = b""
            self.fd, slave = pty.openpty()
            try:
                fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 84, 0, 0))
                vim = subprocess.Popen([VIM, "-Nu", ROOT / ".vimrc", "-n", "-i", "NONE",
                                        "--cmd", "set t_u7= t_RV= t_RF= t_RB=", "+80", "text"],
                                       cwd=home, env=env, stdin=slave, stdout=slave, stderr=slave)
                try:
                    yield self.wait(lambda s: s["cursor"] == 80)
                finally:
                    if vim.poll() is None:
                        vim.kill()
                    vim.wait(timeout=5)
            finally:
                os.close(self.fd)
                os.close(slave)

    def send(self, keys):
        os.write(self.fd, keys.encode())

    def wait(self, predicate):
        deadline = time.monotonic() + 8
        snap = {}
        while time.monotonic() < deadline:
            try:
                snap = json.loads(self.state.read_text())
            except FileNotFoundError:
                pass
            else:
                self.assertFalse(snap["error"], (snap, self.output))
                if predicate(snap):
                    return snap
            if select.select([self.fd], [], [], 0.01)[0]:
                self.output = (self.output + os.read(self.fd, 65536))[-500:]
        self.fail(f"last observation {snap}, PTY ending {self.output!r}")

    def settle(self, start):
        return self.wait(lambda s: s["ms"] >= start["ms"] + 320)

    def test_distance_and_cursor_follow(self):
        with self.session(local="set scrolloff=7") as start:
            self.assertTrue(all(start["maps"][:2]))
            self.assertEqual(start["maps"][2:], ["", ""])
            self.send(DOWN * 5)
            moved = self.wait(lambda s: s["top"] > start["top"])
            end = self.settle(moved)
            top = start["top"]
            frames = end["frames"][len(start["frames"]):]
            self.assertEqual(end["top"], top + 5, frames)
            self.assertGreaterEqual(len(frames), 3, frames)
            self.assertGreaterEqual(frames[-1][0] - frames[0][0], 32, frames)
            self.assertEqual(sorted({f[1] for f in frames}), [f[1] for f in frames])
            self.assertEqual(end["cursor"], max(80, top + 5 + 7))
            self.assertEqual(end["margin"], 7)
            self.assertFalse(end["watching"])
            self.send(UP * 5)
            back = self.wait(lambda s: s["top"] == top)
            self.assertFalse(back["modified"])
            # A slower same-direction report during deceleration may not
            # discard the rows still pending from the preceding burst.
            self.send(DOWN * 6)
            first = self.wait(lambda s: s["top"] > top)
            later = self.wait(lambda s: s["ms"] >= first["ms"] + 60)
            self.send(DOWN)
            self.assertEqual(self.settle(later)["top"], top + 7)

    def test_reversal_keystrokes_and_insert_cancel_tail(self):
        # A busy Vim can present more than one frame before consuming the
        # reverse report, even within one PTY write. Mark that report by
        # its pointer column and sample the view as soon as Vim handles it.
        mark = ("autocmd SafeState * if !exists('g:turn') && getmousepos().screencol == 13"
                " | let g:turn = line('w0') | endif")
        with self.session(local=mark) as start:
            self.send(DOWN * 5 + "\x1b[<64;13;8M")
            turned = self.wait(lambda s: s["turn"])
            self.assertIn(turned["turn"], range(start["top"], start["top"] + 5))
            self.assertEqual(self.settle(turned)["top"], turned["turn"])
            self.send(DOWN * 5 + "gg")
            jumped = self.wait(lambda s: s["cursor"] == 1)
            self.assertEqual(self.settle(jumped)["top"], 1)
            self.send(DOWN * 5 + "i汉字")
            typed = self.wait(lambda s: s["mode"] == "i" and s["modified"])
            settled = self.settle(typed)
            self.assertEqual(settled["top"], typed["top"])
            self.assertTrue(settled["text"].startswith("汉字"))
            self.send("\x1bu")
            self.wait(lambda s: s["mode"] == "n" and not s["modified"])

    def test_partial_motion_stops_an_active_timer_and_keeps_the_next_key(self):
        local = """
if exists('##KeyInputPre')
  set ttimeout ttimeoutlen=80 timeoutlen=1
  autocmd KeyInputPre n if v:event.typed | let g:held = [v:char, line('w0')] | endif
endif
"""
        with self.session(local=local) as start:
            if not start["key_input"]:
                self.skipTest("KeyInputPre requires Vim 9.1.0563 or later")
            for prefix in ("f", "g"):
                with self.subTest(prefix=prefix):
                    self.send(DOWN * 6)
                    self.wait(lambda s: s["top"] >= start["top"] + 2)
                    self.send(prefix)
                    typed = self.wait(lambda s: s["held"][:1] == [prefix])
                    paused = self.settle(typed)
                    self.assertEqual(paused["top"], typed["held"][1])
                    self.assertFalse(paused["watching"])
                    if prefix == "f":
                        self.send("8")
                        start = self.wait(lambda s: s["column"] == 5)
                    else:
                        self.send("k")
                        self.wait(lambda s: s["cursor"] == paused["cursor"] - 1)

    def test_counted_wheel_and_mapped_ctrl_e(self):
        with self.session(local="nnoremap <C-E> gg") as start:
            self.send("3" + DOWN)
            counted = self.wait(lambda s: s["top"] != start["top"])
            self.assertEqual(counted["top"], start["top"] + 3)
            self.send(DOWN * 5)
            self.wait(lambda s: s["top"] >= counted["top"] + 2)
            self.send("\x05")
            mapped = self.wait(lambda s: s["cursor"] == 1)
            self.assertEqual(self.settle(mapped)["top"], 1)

    def test_other_split_and_shift_wheel_keep_native_scrolling(self):
        with self.session() as start:
            self.send(":set nosplitright | vsplit\r")
            split = self.wait(lambda s: s["other"] > 0)
            self.send("\x1b[<65;72;8M")
            other = self.wait(lambda s: s["other"] != split["other"])
            self.assertEqual(other["other"], split["other"] + 3)
            self.assertEqual(other["top"], split["top"])
            self.assertEqual(other["cursor"], start["cursor"])
            self.send("\x1b[<69;12;8M")
            shifted = self.wait(lambda s: s["top"] != split["top"])
            self.assertGreater(shifted["top"], split["top"] + 3)

    def test_top_bottom_and_wrapped_last_line(self):
        with self.session():
            self.send("gg")
            top = self.wait(lambda s: s["cursor"] == 1)
            self.send(UP * 5)
            self.assertEqual(self.settle(top)["top"], 1)
            self.send("G")
            bottom = self.wait(lambda s: s["cursor"] == 180)
            self.send(DOWN * 5)
            self.assertEqual(self.settle(bottom)["top"], bottom["top"])
            self.send(':set scrolloff=0 | %delete _ | call setline(1, repeat("中", 1400))\rggzt')
            wrapped = self.wait(lambda s: s["bottom"] == 1 and s["text"].startswith("中"))
            # Verify each wrapped row in both directions independently of
            # the timer's stale-burst deadline on a busy renderer.
            offsets = [wrapped["frames"][-1][2]]
            for wheel in (DOWN, DOWN, DOWN, UP, UP, UP):
                self.send(wheel)
                step = self.wait(lambda s: s["frames"][-1][2] != offsets[-1])
                offsets.append(step["frames"][-1][2])
                self.assertEqual(step["top"], 1)
                self.wait(lambda s: s["ms"] >= step["ms"] + 60)
            self.assertEqual(offsets[0], 0)
            self.assertEqual(offsets[:4], sorted(set(offsets[:4])))
            self.assertEqual(offsets[4:], offsets[2::-1])

    def test_opt_out_and_user_bindings(self):
        for config in ({"TERM_PROGRAM": "other"}, {"TMUX": "nested"}, {"STY": "nested"},
                       {"before": "let g:jterm_vim9_bridge_loaded = 1"},
                       {"before": "let g:jvide_terminal_scroll = 0"},
                       {"before": "let g:jvide_terminal_mouse = 0"},
                       {"local": "set mouse="}, {"local": "set ttymouse=xterm2"}):
            with self.subTest(config=config), self.session(**config) as start:
                self.assertEqual(start["maps"][:2], ["", ""])
        with self.session(local="nnoremap <ScrollWheelDown> gg") as start:
            self.assertEqual(start["maps"][:2], ["gg", ""])
            self.send(DOWN)
            self.wait(lambda s: s["cursor"] == 1)


if __name__ == "__main__":
    unittest.main()
