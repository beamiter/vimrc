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
RIGHT_DOWN, RIGHT_UP = "\x1b[<65;72;8M", "\x1b[<64;72;8M"
LEFT, RIGHT = "\x1b[<66;12;8M", "\x1b[<67;12;8M"
OTHER_LEFT, OTHER_RIGHT = "\x1b[<66;72;8M", "\x1b[<67;72;8M"
WATCH = r"""
let g:start = reltime()
let g:frames = []
let g:other_frames = []
let g:switches = 0
autocmd WinEnter,WinLeave,BufEnter,BufLeave * let g:switches += 1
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
        \ 'other': 0, 'win': win_getid(), 'switches': g:switches, 'left': winsaveview().leftcol,
        \ 'horizontal': [maparg('<ScrollWheelLeft>', 'n'), maparg('<ScrollWheelRight>', 'n')],
        \ 'maps': [maparg('<ScrollWheelDown>', 'n'), maparg('<ScrollWheelUp>', 'n'),
        \          maparg('<ScrollWheelDown>', 'x'), maparg('<ScrollWheelDown>', 'i')]}
  if winnr('$') > 1
    let id = win_getid(2)
    let snap.other = line('w0', id)
    let snap.other_left = get(getwininfo(id)[0], 'leftcol', -1)
    if snap.other_left < 0
      let snap.other_left = str2nr(trim(win_execute(id, 'echo winsaveview().leftcol')))
    endif
    let snap.other_cursor = line('.', id)
    let snap.other_modified = getbufvar(winbufnr(id), '&modified')
    if empty(g:other_frames) || g:other_frames[-1][1] != snap.other
      call add(g:other_frames, [ms, snap.other])
    endif
    let snap.other_frames = g:other_frames
    let snap.context = [win_getid(), winnr('#'), bufnr(), bufnr('#'), g:switches,
          \ getjumplist(), getjumplist(2), getreg('"'), getreg('z'), getreg('/'), getreg(':')]
  endif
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
            (home / "second").write_text("".join(f"second {i}\n" for i in range(1, 181)))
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

    def test_hovered_buffer_scrolls_without_taking_keyboard_focus(self):
        with self.session(local='set scrolloff=7\nlet @z="保留"\nlet @"="untouched"\nlet @/="needle"'):
            self.send(":set nosplitright | vsplit second\r90Gzz")
            split = self.wait(lambda s: s["other"] and s["cursor"] == 90)
            self.send(RIGHT_DOWN * 5)
            moved = self.wait(lambda s: s["other"] > split["other"])
            end = self.settle(moved)
            frames = end["other_frames"][len(split["other_frames"]):]
            self.assertEqual(end["other"], split["other"] + 5, frames)
            self.assertGreaterEqual(len(frames), 2, frames)
            self.assertEqual([row for _, row in frames], sorted({row for _, row in frames}))
            self.assertEqual(end["other_cursor"], max(split["other_cursor"], end["other"] + 7))
            for key in ("context", "top", "cursor", "column", "mode", "modified"):
                self.assertEqual(end[key], split[key], key)
            self.send(RIGHT_UP * 5 + "i汉字")
            typed = self.wait(lambda s: s["mode"] == "i" and s["text"].startswith("汉字second 90"))
            stopped = self.settle(typed)
            self.assertEqual(stopped["other"], typed["other"])
            self.assertLess(stopped["other"], end["other"])
            self.assertFalse(stopped["other_modified"])
            self.assertEqual(stopped["win"], split["win"])
            self.assertEqual(stopped["switches"], split["switches"])

    def test_shared_buffer_switches_target_and_shift_keeps_native_page_scroll(self):
        with self.session() as start:
            self.send(":set nosplitright | vsplit\r")
            split = self.wait(lambda s: s["other"] > 0)
            self.send(RIGHT_DOWN)
            other = self.wait(lambda s: s["other"] != split["other"])
            self.assertEqual(other["other"], split["other"] + 1)
            self.assertEqual(other["top"], split["top"])
            self.assertEqual(other["cursor"], start["cursor"])
            self.send(RIGHT_DOWN * 5 + DOWN)
            changed = self.wait(lambda s: s["top"] > split["top"])
            settled = self.settle(changed)
            self.assertEqual(settled["top"], split["top"] + 1)
            self.assertEqual(settled["other"], changed["other"])
            self.assertEqual(settled["context"], split["context"])
            self.send("\x1b[<69;12;8M")
            shifted = self.wait(lambda s: s["top"] != settled["top"])
            self.assertGreater(shifted["top"], split["top"] + 3)

    def test_horizontal_split_and_closed_target(self):
        with self.session():
            self.send(":set nosplitbelow | split\r")
            split = self.wait(lambda s: s["other"] > 0)
            self.send("\x1b[<65;12;18M")
            moved = self.wait(lambda s: s["other"] != split["other"])
            self.assertEqual(moved["other"], split["other"] + 1)
            self.assertEqual(moved["top"], split["top"])
            self.assertEqual(moved["context"], split["context"])
            self.send("\x1b[<65;12;18M" * 5 + ":only\r")
            closed = self.wait(lambda s: not s["other"] and s["mode"] == "n")
            after = self.settle(closed)
            self.assertEqual(after["win"], split["win"])
            self.assertEqual(after["top"], closed["top"])
            self.assertFalse(after["watching"])

    def test_sideways_wheel_across_five_terminals(self):
        profile = Path(os.getenv("JTERM_CORE_ROOT", ROOT.parent / "jterm_core"))
        profile /= "crates/jterm_runtime/terminfo/jterm-256color.bin"
        for host in ("Anvil", "Forge-kitty", "ember", "FROST", "aether-kitty"):
            env = {"TERM_PROGRAM": host}
            if host == "aether-kitty" and profile.is_file():
                env.update(TERM="jterm-256color", TERMINFO="hex:" + profile.read_bytes().hex())
            with self.subTest(host=host), self.session(**env) as start:
                self.assertTrue(all(start["horizontal"]))
                self.send(':setlocal nowrap | call setline(80, repeat("中文", 60))\r')
                self.wait(lambda s: s["modified"])
                # The default sidescrolloff bisects a double-width character
                # at every second step. Neither step should snap back.
                for left in (1, 2, 3):
                    self.send(RIGHT)
                    step = self.wait(lambda s: s["left"] > left - 1)
                    self.assertEqual((step["left"], step["cursor"]), (left, 80))
                    self.assertEqual((step["column"] - 1) % 3, 0)
                self.send(LEFT * 3)
                self.wait(lambda s: not s["left"])
                self.send(":set nosplitright | vsplit second\r90Gzz")
                split = self.wait(lambda s: s["other"] and s["cursor"] == 90)
                self.send(RIGHT_DOWN * 3 + OTHER_RIGHT * 4)
                moved = self.wait(lambda s: s["other_left"] > 0)
                end = self.settle(moved)
                self.assertEqual((end["other_left"], end["other"]), (4, split["other"] + 3))
                self.assertEqual(end["other_cursor"], 80)
                for key in ("context", "left", "top", "cursor", "column"):
                    self.assertEqual(end[key], split[key], key)
                self.send(OTHER_LEFT * 4 + "i汉字")
                typed = self.wait(lambda s: s["text"].startswith("汉字second"))
                self.assertEqual((typed["other_left"], typed["win"]), (0, split["win"]))

    def test_sideways_stops_at_end_and_leaves_wrapped_and_short_lines_alone(self):
        with self.session():
            # Eight spaces followed by 80 letters, in an 84-cell text area.
            self.send(':set nowrap nonumber norelativenumber signcolumn=no tabstop=8'
                      ' | call setline(80, ["\\t" .. repeat("a", 80), repeat("b", 180)])\r')
            self.wait(lambda s: s["modified"])
            self.send(RIGHT * 9)
            end = self.settle(self.wait(lambda s: s["left"] > 0))
            self.assertEqual((end["left"], end["cursor"], end["column"]), (4, 80, 3))
            self.send(LEFT * 8 + "k")
            short = self.wait(lambda s: s["cursor"] == 79)
            self.send(RIGHT * 5)
            stopped = self.settle(short)
            self.assertEqual((stopped["left"], stopped["cursor"]), (0, 79))
            self.send(":set wrap\r81G")
            wrapped = self.wait(lambda s: s["cursor"] == 81)
            self.send(RIGHT * 4)
            after = self.settle(wrapped)
            self.assertEqual((after["left"], after["column"]), (0, wrapped["column"]))

    def test_sideways_preserves_native_scroll_in_guarded_split(self):
        for guard in ("setlocal diff", "setlocal cursorbind", "nnoremap <buffer> <ScrollWheelLeft> gg"):
            with self.subTest(guard=guard), self.session():
                self.send(':setlocal nowrap | call setline(80, repeat("a", 240))\r'
                          f':{guard}\r:set nosplitright | vsplit second\r90Gzz')
                split = self.wait(lambda s: s["other"] and s["cursor"] == 90)
                self.send(OTHER_RIGHT)
                moved = self.wait(lambda s: s["other_left"] > 0)
                self.assertEqual(moved["other_left"], 6)
                self.assertEqual(moved["win"], split["win"])

    def test_hovered_gutter_and_status_line_keep_native_behavior(self):
        with self.session():
            self.send(":set nosplitright | vsplit\r")
            split = self.wait(lambda s: s["other"] > 0)
            for x, y in ((44, 8), (72, 23)):
                self.send(f"\x1b[<65;{x};{y}M")
                moved = self.wait(lambda s: s["other"] != split["other"])
                self.assertEqual(moved["other"], split["other"] + 3)
                self.assertEqual(moved["win"], split["win"])
                split = moved

    def test_target_changes_in_place_cancel_queued_scroll(self):
        local = """
function! ModifyOther() abort
  if !exists('g:turn') && winnr('$') == 2 && getmousepos().screencol == 72
    let g:turn = line('w0', win_getid(2))
    call setbufline(winbufnr(2), 1, 'changed')
  endif
endfunction
autocmd SafeState * call ModifyOther()
"""
        with self.session(local=local):
            self.send(":set nosplitright | vsplit second\r")
            split = self.wait(lambda s: s["other"] > 0)
            self.send(RIGHT_DOWN * 5)
            changed = self.wait(lambda s: s["turn"] and s["other_modified"])
            self.assertGreater(changed["turn"], split["other"])
            self.assertEqual(self.settle(changed)["other"], changed["turn"])

    def test_special_or_locally_mapped_target_keeps_vim_scrolling(self):
        for setting in ("setlocal buftype=nofile", "nnoremap <buffer> <ScrollWheelUp> gg"):
            with self.subTest(setting=setting), self.session():
                self.send(f":{setting}\r:set nosplitright | vsplit second\r")
                split = self.wait(lambda s: s["other"] > 0)
                self.send(RIGHT_DOWN)
                moved = self.wait(lambda s: s["other"] != split["other"])
                self.assertEqual(moved["other"], split["other"] + 3)
                self.assertEqual(moved["win"], split["win"])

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
                self.assertEqual(start["horizontal"], ["", ""])
        with self.session(local="nnoremap <ScrollWheelLeft> gg") as start:
            self.assertEqual(start["horizontal"], ["gg", ""])
            self.assertTrue(all(start["maps"][:2]))
            self.send(LEFT)
            self.wait(lambda s: s["cursor"] == 1)
        with self.session(local="nnoremap <ScrollWheelDown> gg") as start:
            self.assertEqual(start["maps"][:2], ["gg", ""])
            self.assertTrue(all(start["horizontal"]))
            self.send(DOWN)
            self.wait(lambda s: s["cursor"] == 1)


if __name__ == "__main__":
    unittest.main()
