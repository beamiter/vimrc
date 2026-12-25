#!/usr/bin/env python3
"""Drive the ordinary Vim menus with real terminal mouse events and no bridge."""
import fcntl
import json
import os
import pty
import select
import shutil
import signal
import struct
import subprocess
import tempfile
import termios
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VIM = os.getenv("VIM9_TEST_VIM") or shutil.which("vim")
# Inspect the actual scrolled popup in this PTY. The source window must never
# be used as a proxy for popup geometry or receive a click during filtering.
WATCH = r"""
set mouse=a ttymouse=sgr mousetime=900
let g:picked = ''
command! SimpleFinderFiles let g:picked = 'files'
command! SimpleFinderLines let g:picked = 'lines'
function! Watch(timer) abort
  let snap = {'source': [line('.'), col('.'), b:changedtick, &modified], 'picked': g:picked}
  let snap.id = win_getid()
  let snap.layout = winlayout()[0]
  let snap.tabs = tabpagenr('$')
  let snap.views = map(getwininfo(), {_, w -> [w.winid, w.bufnr, getcurpos(w.winid)[1:2]]})
  let snap.text = getline(5)
  for id in popup_list()
    let kind = getwinvar(id, 'vimrc_go', 0) ? 'go' : getwinvar(id, 'vimrc_actions', 0) ? 'actions' : ''
    if !empty(kind)
      let snap.kind = kind
      let snap.pos = popup_getpos(id)
      let snap.at = line('.', id)
      let snap.title = popup_getoptions(id).title
      let snap.rows = getbufline(winbufnr(id), 1, '$')
      let snap.error = v:errmsg
    endif
  endfor
  call writefile([json_encode(snap)], 'state.tmp')
  call rename('state.tmp', 'state.json')
endfunction
autocmd VimEnter * call timer_start(30, function('Watch'), {'repeat': -1})
"""


class Navigation(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="jvide-navigation-")
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)
        (home / ".vimrc.local").write_text(WATCH)
        (home / "text").write_text("".join(f"中文 {i}\n" for i in range(1, 41)))
        self.state = home / "state.json"
        env = dict(HOME=temp.name, TERM="xterm-256color", TERM_PROGRAM="forge-kitty",
                   LANG="C.UTF-8", PATH=os.environ["PATH"], VIMRC_SKIP_UPDATE_CHECK="1",
                   VIMRC_SKIP_PLUGINS="1")
        master, slave = pty.openpty()
        self.fd = master
        self.addCleanup(os.close, master)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 15, 54, 0, 0))
        try:
            self.vim = subprocess.Popen([VIM, "-Nu", ROOT / ".vimrc", "-n", "-i", "NONE", "text"],
                                        env=env, cwd=home, stdin=slave, stdout=slave, stderr=slave)
        finally:
            os.close(slave)
        self.addCleanup(self.stop)
        self.output = b""
        self.origin = self.wait(lambda s: s.get("source"))["source"]

    def stop(self):
        if self.vim.poll() is None:
            self.vim.kill()
        self.vim.wait(timeout=5)

    def wait(self, predicate):
        deadline = time.monotonic() + 10
        data = {}
        while time.monotonic() < deadline:
            try:
                data = json.loads(self.state.read_text())
            except FileNotFoundError:
                pass
            else:
                if predicate(data):
                    return data
            if select.select([self.fd], [], [], 0.02)[0]:
                self.output = (self.output + os.read(self.fd, 65536))[-480:]
        self.fail(f"last observation {data}, PTY ending {self.output!r}")

    def send(self, text):
        os.write(self.fd, text.encode())

    def resize(self, height, width):
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", height, width, 0, 0))
        os.kill(self.vim.pid, signal.SIGWINCH)

    def mouse(self, menu, row, button=0):
        pos = menu["pos"]
        y = pos["core_line"] + row - pos["firstline"]
        self.assertTrue(pos["core_line"] <= y < pos["core_line"] + pos["core_height"], pos)
        seq = f"\x1b[<{button};{pos['core_col'] + 3};{y}"
        self.send(seq + "M" + (seq + "m" if button == 0 else ""))

    def test_scrolled_menu_uses_visible_row_and_cancel_keeps_source(self):
        self.send(":VimrcActions\r\x1bOF")  # End on an xterm application keypad
        last = self.wait(lambda s: s.get("kind") == "actions" and s["at"] == len(s["rows"])
                         and s["pos"]["firstline"] > 1)
        first = last["pos"]["firstline"]
        self.assertGreater(first, 1)
        self.assertIn(f"{last['at']}/{len(last['rows'])}", last["title"])
        self.mouse(last, first + 1)
        selected = self.wait(lambda s: s.get("at") == first + 1)
        self.assertEqual(selected["source"], self.origin)
        self.assertIn(f"{first + 1}/{len(last['rows'])}", selected["title"])
        self.mouse(selected, first + 1, 64)
        wheel = self.wait(lambda s: s.get("at") == first)
        self.assertIn(f"{first}/{len(last['rows'])}", wheel["title"])
        self.send("\x1b")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], self.origin)

    def test_resize_keeps_preview_target_visible(self):
        self.send(" fj:20:4")
        self.wait(lambda s: any("中文 20" in row for row in s.get("rows", [])))
        for height, width in [(8, 38), (40, 110)]:
            self.resize(height, width)
            menu = self.wait(lambda s: s.get("kind") == "go" and
                             s["pos"]["core_width"] == min(width - 5, 64) and
                             len(s["rows"]) == min(height - 5, 9))
            row = next(i for i, line in enumerate(menu["rows"], 1) if line.startswith(">"))
            self.assertIn("中文 20", menu["rows"][row - 1])
            self.assertTrue(menu["pos"]["firstline"] <= row <= menu["pos"]["lastline"])
            self.assertEqual(menu["source"], self.origin)
        self.send("\r")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"][:2], [20, 4])

    def test_compact_preview_help_scrolls_without_moving_the_target(self):
        self.resize(7, 20)
        self.send(" fj:20:4")
        preview = self.wait(lambda s: ":20:4" in s.get("title", ""))
        self.assertIn("F1", preview["title"])
        self.send("\x1bOP")  # xterm F1
        help_menu = self.wait(lambda s: "按键" in s.get("title", ""))
        self.assertEqual(help_menu["pos"]["core_width"], 15)
        self.assertIn("Ctrl-V 左右分屏", help_menu["rows"])
        self.assertFalse(any("…" in line for line in help_menu["rows"]))
        self.mouse(help_menu, 1, 65)
        self.wait(lambda s: s.get("at") == 2)
        self.send("\x1bOF")
        self.wait(lambda s: s.get("at") == len(help_menu["rows"]) and s["pos"]["firstline"] > 1)
        self.resize(30, 105)
        self.wait(lambda s: s.get("pos", {}).get("firstline") == 1 and "按键" in s["title"])
        self.send("\x1b")
        restored = self.wait(lambda s: ":20:4" in s.get("title", ""))
        self.assertEqual(restored["source"], self.origin)
        self.assertIn("20/40", restored["title"])
        self.send("\r")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"][:2], [20, 4])

    def test_narrow_resize_keeps_the_wide_target_in_the_preview(self):
        self.send(":set nomore\r fj:20:4")
        self.wait(lambda s: any("中文 20" in row for row in s.get("rows", [])))
        self.resize(7, 12)
        tiny = self.wait(lambda s: s.get("pos", {}).get("core_width") == 7)
        self.assertEqual(tiny["error"], "")
        self.assertTrue(any(row.startswith(">") and "文" in row for row in tiny["rows"]))
        self.assertEqual(tiny["source"], self.origin)
        self.send("\r")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"][:2], [20, 4])

    def test_filtered_actions_keep_selection_when_leaving_shortcuts(self):
        self.send(" vAfinder\x1bOB")
        actions = self.wait(lambda s: "finder" in s.get("title", "") and s["at"] == 2)
        self.assertIn("2/2", actions["title"])
        self.send("\x07")  # Ctrl-G also works where the terminal intercepts F1
        self.wait(lambda s: "按键" in s.get("title", ""))
        self.send("\x06\x15x\r")  # no favorites, query changes or dispatch inside the guide
        restored = self.wait(lambda s: s.get("title") == actions["title"])
        self.assertEqual(restored["rows"], actions["rows"])
        self.assertEqual(restored["at"], 2)
        self.assertEqual(restored["picked"], "")
        self.send("\r")
        self.assertEqual(self.wait(lambda s: s.get("picked") == "lines")["source"], self.origin)

    def test_preview_opens_the_live_buffer_in_a_new_view(self):
        self.send("5G0i写\x1b0")
        origin = self.wait(lambda s: s["source"][:2] == [5, 1] and s["text"] == "写中文 5")
        self.assertTrue(origin["source"][3])
        for key, layout, tabs in (("\x16", "row", 1), ("\x18", "col", 1), ("\x14", "leaf", 2)):
            with self.subTest(layout=layout):
                self.send(" fj:99" + key)
                invalid = self.wait(lambda s: "行号" in "".join(s.get("rows", [])))
                self.assertEqual(invalid["views"], origin["views"])
                self.send("\x15+12:4" + key)
                opened = self.wait(lambda s: "kind" not in s and s["id"] != origin["id"])
                self.assertEqual(opened["layout"], layout)
                self.assertEqual(opened["tabs"], tabs)
                self.assertEqual(opened["views"], [*origin["views"],
                                 [opened["id"], origin["views"][0][1], [17, 4]]])
                self.assertEqual(opened["source"], [17, 4, *origin["source"][2:]])
                self.assertEqual(opened["text"], origin["text"])
                self.send(":close\r")
                self.wait(lambda s: s["views"] == origin["views"])

    def test_small_split_failure_keeps_normal_mode(self):
        self.resize(7, 25)
        self.send(":set winwidth=15 winminwidth=15\r fj:25")
        menu = self.wait(lambda s: any("中文 25" in row for row in s.get("rows", [])))
        self.send("\x16")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["views"], menu["views"])
        self.send("j")
        moved = self.wait(lambda s: s["source"][0] == 2)
        self.assertEqual(moved["id"], menu["id"])
        self.assertEqual(moved["source"][2:], self.origin[2:])

    def test_mouse_on_navigation_preview_and_actions(self):
        self.send(" fj")
        menu = self.wait(lambda s: s.get("kind") == "go")
        index = next(i for i, row in enumerate(menu["rows"], 1) if "跳到行列" in row)
        self.mouse(menu, index)
        self.wait(lambda s: s.get("at") == index)
        self.mouse(menu, index)
        self.wait(lambda s: "中文 1" in "".join(s.get("rows", [])))
        self.send("15:4")
        preview = self.wait(lambda s: any("15  中文 15" in row for row in s.get("rows", [])))
        self.mouse(preview, 2, 65)
        current = self.wait(lambda s: any(row.startswith(">") and "中文 16" in row
                                          for row in s.get("rows", [])))
        self.assertEqual(current["source"], self.origin)
        row = next(i for i, line in enumerate(current["rows"], 1) if "中文 14" in line)
        self.mouse(current, row)
        self.mouse(current, row)
        jumped = self.wait(lambda s: "kind" not in s)
        self.assertEqual(jumped["source"], [14, 4, *self.origin[2:]])
        self.send("\x0f:VimrcActions finder\r")
        actions = self.wait(lambda s: s.get("kind") == "actions")
        self.assertEqual(actions["source"], self.origin)
        self.mouse(actions, 1, 65)
        second = self.wait(lambda s: s.get("at") == 2)
        self.assertIn("查找", "".join(second["rows"]))
        self.assertEqual(second["picked"], "")
        self.mouse(second, 2)
        self.mouse(second, 2)
        done = self.wait(lambda s: s.get("picked") == "lines")
        self.assertEqual(done["source"], self.origin)


if __name__ == "__main__":
    unittest.main()
