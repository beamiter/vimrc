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
CTRL_UP, CTRL_DOWN = "\x1b[1;5A", "\x1b[1;5B"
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
  let snap.mode = mode()
  if snap.mode ==# 't'
    let snap.shell_title = popup_getoptions(win_getid()).title
  endif
  let snap.cursor = screenpos(win_getid(), line('.'), col('.'))
  let snap.caps = [&t_ve, &t_vi, &t_SI, &t_EI]
  let snap.screen = [&lines, &columns]
  let mouse = getmousepos()
  let snap.mouse = [mouse.screencol, mouse.screenrow]
  let snap.layout = winlayout()[0]
  let snap.tabs = tabpagenr('$')
  let snap.views = map(getwininfo(), {_, w -> [w.winid, w.bufnr, getcurpos(w.winid)[1:2]]})
  let snap.text = getline(5)
  if get(b:, 'vimrc_workbench_report', 0)
    let snap.report = getline(1, 15)
  endif
  for id in popup_list()
    let kind = getwinvar(id, 'vimrc_go', 0) ? 'go' : getwinvar(id, 'vimrc_actions', 0) ? 'actions'
          \ : getwinvar(id, 'jvide_terminals', 0) ? 'hosts' : ''
    if !empty(kind)
      let snap.kind = kind
      let snap.pos = popup_getpos(id)
      let snap.at = line('.', id)
      let snap.title = popup_getoptions(id).title
      let snap.title_width = strwidth(snap.title)
      let snap.border = map(range(1, &columns), {_, c -> screenstring(snap.pos.line, c)})
      let snap.rows = getbufline(winbufnr(id), 1, '$')
      let snap.message = v:statusmsg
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

    def mouse(self, menu, row, button=0, cell=3):
        pos = menu["pos"]
        y = pos["core_line"] + row - pos["firstline"]
        self.assertTrue(pos["core_line"] <= y < pos["core_line"] + pos["core_height"], pos)
        seq = f"\x1b[<{button};{pos['core_col'] + cell};{y}"
        self.send(seq + "M" + (seq + "m" if button == 0 else ""))

    def click_title(self, menu, label, offset=0):
        # Physical cells include the continuation cell of a wide character.
        cells = menu["border"]
        start = next(i for i in range(len(cells)) if cells[i:i + len(label)] == list(label))
        seq = f"\x1b[<0;{start + 1 + offset};{menu['pos']['line']}"
        self.send(seq + "M" + seq + "m")

    def test_edit_line_without_retyping_the_column(self):
        self.send(" fj:13:4" + "\x1bOD" * 3 + "\x1b[3~4")  # Left three, Delete, 4
        preview = self.wait(lambda s: ":14▏:4" in s.get("title", ""))
        self.assertTrue(any(r.startswith(">") and "中文 14" in r for r in preview["rows"]))
        self.assertEqual(preview["source"], self.origin)
        self.send("\x07")
        guide = self.wait(lambda s: "按键" in s.get("title", ""))
        self.assertIn("Ctrl-A 开头", guide["rows"])
        self.send("\x1b")
        self.wait(lambda s: s.get("title") == preview["title"])
        self.send("\x1b[3~")  # temporarily invalid 144
        invalid = self.wait(lambda s: ":14▏4" in s.get("title", ""))
        self.assertIn("行号", invalid["rows"][0])
        self.send(":\x05\x1b[1;5D")  # Ctrl-E, Ctrl-Left to start of byte column
        restored = self.wait(lambda s: ":14:▏4" in s.get("title", ""))
        self.assertEqual(restored["rows"], preview["rows"])
        self.send("\r")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], [14, 4, *self.origin[2:]])

    def test_terminal_report_reads_the_source_mapping_and_wrap_setting(self):
        self.send(":argadd next.txt\r vw")
        report = self.wait(lambda s: s.get("report"))["report"]
        self.assertIn("Terminal: Forge", report)
        self.assertIn("Editor: terminal Vim  ·  xterm-256color", report)
        self.assertIn("Mouse: sgr", report)
        self.assertIn("Vertical wheel: one row per report", report)
        self.assertIn("Horizontal wheel: use :setlocal nowrap to pan", report)
        self.assertIn("Arguments: 2 files  ·  :JVideArgs", "\n".join(report))
        self.send("q:setlocal nowrap\r:nnoremap <buffer> <ScrollWheelUp> <Nop>\r vw")
        changed = self.wait(lambda s: "Horizontal wheel: one cell per report" in s.get("report", []))
        self.assertIn("Vertical wheel: Vim or user mapping", changed["report"])
        self.send("q")
        self.assertEqual(self.wait(lambda s: "report" not in s)["source"], self.origin)

    def host_arguments_ready(self, snapshot):
        # The shell creates its output file before printf writes the arguments.
        path = self.state.parent / "opened"
        return "kind" not in snapshot and path.exists() and len(path.read_text().splitlines()) >= 3

    def test_click_copy_location_keeps_the_target_and_source(self):
        self.resize(25, 100)
        self.send("5G0l vT4")
        menu = self.wait(lambda s: s.get("at") == 4 and "制" in s.get("border", []))
        self.click_title(menu, "制", 1)
        copied = self.wait(lambda s: "定位命令" in s.get("message", ""))
        self.assertEqual((copied["at"], copied["source"]), (4, menu["source"]))
        self.send("\x1b:call writefile([getreg('\"')], 'location')\r")
        path = self.state.parent / "location"
        self.wait(lambda s: "kind" not in s and path.is_file() and path.stat().st_size)
        self.assertEqual(path.read_text().strip(), f"jvide --tui --at 5:4 -- '{self.state.parent}/text'")

    def test_choose_a_shell_with_the_mouse_and_keep_the_edited_source(self):
        # An isolated bundle takes precedence even if the developer has
        # installed all five terminals or built them in this checkout.
        home = self.state.parent
        checkout = home / "JVide"
        (checkout / "utils").mkdir(parents=True)
        shutil.copy2(ROOT / "utils/jvide", checkout / "utils/jvide")
        host = checkout / "target/terminals/aether/current/aether"
        host.parent.mkdir(parents=True)
        host.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\" >> \"$HOME/opened\"\n")
        host.chmod(0o700)
        (home / "src").mkdir()
        (home / "pyproject.toml").touch()
        self.send(":let g:jvide_root = $HOME .. '/JVide'\r:edit src/new.txt\rihello\x1b")
        edited = self.wait(lambda s: s["source"][-1] and s["mode"] == "n")["source"]
        self.send(" vT")
        menu = self.wait(lambda s: s.get("kind") == "hosts")
        self.assertIn("项目根目录", menu["title"])
        self.assertIn("当前", menu["rows"][menu["at"] - 1])
        self.assertIn("本地构建", menu["rows"][-1])
        self.click_title(menu, "Tab")
        menu = self.wait(lambda s: "文件目录" in s.get("title", ""))
        self.assertIn("src", menu["title"])
        self.mouse(menu, 5)
        menu = self.wait(lambda s: s.get("at") == 5)
        self.assertFalse((home / "opened").exists())
        self.mouse(menu, 5)
        result = self.wait(self.host_arguments_ready)
        self.assertEqual(result["source"], edited)
        self.assertEqual((home / "opened").read_text().splitlines(), ["--terminal", "--", str(home / "src")])
        self.assertFalse((home / "src/new.txt").exists())

    def test_click_embedded_shell_caption_and_return(self):
        # Leave just 54 columns for a deep directory and both actions.
        folder = self.state.parent / ("结算" * 16)
        folder.mkdir()
        self.send(":let &rtp = g:jvide_root .. '/runtime,' .. &rtp\r"
                  ":let g:simpleterminal_shell = '/bin/sh'\r:runtime plugin/simpleterminal.vim\r"
                  f":edit {folder.name}/cart.py\r")
        original = self.wait(lambda s: s["text"] == "" and s["mode"] == "n")["source"]
        self.send(":JVideTerminals!\r")
        menu = self.wait(lambda s: "s 内嵌" in s.get("title", "") and "嵌" in s["border"])
        self.assertIn("Enter", menu["title"])
        self.assertIn("结算", menu["title"])
        self.click_title(menu, "嵌")
        shell = self.wait(lambda s: s["mode"] == "t")
        self.assertIn("F8 隐藏", shell["shell_title"])
        self.assertIn("结算", shell["shell_title"])
        self.send("pwd > .inside\r")
        result = folder / ".inside"
        self.wait(lambda _: result.exists() and result.read_text().strip() == str(folder))
        self.send("\x1b[19~")
        back = self.wait(lambda s: s["mode"] == "n" and "kind" not in s)
        self.assertEqual(back["source"], original)
        self.send(":SimpleTerminalKill\r")

    def test_missing_window_keeps_choice_and_clicking_enter_rechecks_program(self):
        home = self.state.parent
        checkout = home / "JVide"
        (checkout / "utils").mkdir(parents=True)
        shutil.copy2(ROOT / "utils/jvide", checkout / "utils/jvide")
        self.resize(25, 100)
        self.send(":let g:jvide_root = $HOME .. '/JVide'\r:let $PATH = $HOME\r vT")
        menu = self.wait(lambda s: "Enter 新窗" in s.get("title", ""))
        self.assertIn("未找到", menu["rows"][1])
        self.click_title(menu, "Enter")
        self.send("3\t")
        kept = self.wait(lambda s: s.get("at") == 3 and "文件目录" in s["title"])
        self.assertEqual(menu["id"], kept["id"])
        self.assertEqual(kept["source"], self.origin)
        (home / "python3").symlink_to(shutil.which("python3"))
        host = home / "ember"
        host.write_text("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$HOME/opened\"\n")
        host.chmod(0o700)
        self.click_title(kept, "Enter", offset=7)
        self.wait(self.host_arguments_ready)
        self.assertEqual((home / "opened").read_text().splitlines(), ["--terminal", "--", str(home)])

    def test_initials_cycle_and_directory_caption_switches_without_launching(self):
        home = self.state.parent
        folder = home / ("商品" * 12) / "src" / "交付"
        folder.mkdir(parents=True)
        (home / "pyproject.toml").touch()
        self.send(f":edit {folder.relative_to(home)}/item.py\ri待保存\x1b")
        edited = self.wait(lambda s: s["source"][-1] and s["mode"] == "n")
        self.send(" vT")
        menu = self.wait(lambda s: "项目根目录" in s.get("title", "") and "项" in s["border"])
        self.click_title(menu, "项", 1)  # the second cell of a wide glyph
        self.wait(lambda s: "文件目录 …/src/交付" in s.get("title", ""))
        for key, number in (("F", 4), ("f", 2), ("a", 5), ("a", 1), ("e", 3)):
            self.send(key)
            current = self.wait(lambda s: s.get("at") == number)
            self.assertIn("文件目录", current["title"])
        self.click_title(current, "付")
        restored = self.wait(lambda s: "项目根目录" in s.get("title", ""))
        self.assertEqual(restored["at"], 3)
        self.send("\x1b")
        back = self.wait(lambda s: "kind" not in s)
        self.assertEqual((back["source"], back["views"]), (edited["source"], edited["views"]))
        self.assertFalse((folder / "item.py").exists())

    def test_host_refresh_updates_missing_and_replaced_launchers_in_place(self):
        home = self.state.parent
        checkout = home / "JVide"
        checkout.mkdir()
        host = home / "forge"
        host.write_text("#!/bin/sh\nexit 1\n")
        host.chmod(0o700)
        self.resize(25, 100)
        self.send(":let g:jvide_root = $HOME .. '/JVide'\r:let $PATH = $HOME\r:JVideTerminals!\r")
        menu = self.wait(lambda s: "r 刷新" in s.get("title", "") and "刷" in s["border"])
        self.assertIn("PATH", menu["rows"][1])
        host.rename(home / "frost")
        self.send("\r")  # vanished after opening, so update all rows and keep the menu
        missing = self.wait(lambda s: s.get("at") == 2 and "未找到" in s["rows"][1])
        self.assertIn("PATH", missing["rows"][3])
        local = checkout / "target/terminals/forge/current/forge"
        local.parent.mkdir(parents=True)
        (home / "frost").rename(local)
        self.click_title(missing, "刷")
        found = self.wait(lambda s: s.get("at") == 2 and "本地构建" in s["rows"][1])
        self.assertIn("未找到", found["rows"][3])
        self.assertIn("可用宿主 1/5", found["message"])
        self.resize(10, 26)
        self.wait(lambda s: s["screen"] == [10, 26] and "本地" in s["rows"][1])
        local.unlink()
        self.send("r")
        narrow = self.wait(lambda s: s.get("at") == 2 and "缺失" in s["rows"][1])
        self.assertIn("当前", narrow["rows"][1])
        self.assertIn("文件", narrow["title"])
        self.assertIn("可用宿主 0/5", narrow["message"])
        self.assertEqual(narrow["source"], self.origin)
        self.send("q")
        self.wait(lambda s: "kind" not in s)

    def test_host_picker_palette_resize_guide_and_cancel(self):
        self.send(":VimrcActions JVideTerminals\r")
        actions = self.wait(lambda s: s.get("kind") == "actions")
        self.assertIn("JVideTerminals", actions["rows"][0])
        self.send("\r")
        menu = self.wait(lambda s: s.get("kind") == "hosts")
        self.assertEqual(menu["at"], 2)
        self.send("5\t")
        self.wait(lambda s: s.get("at") == 5 and "文件目录" in s["title"])
        self.resize(10, 26)
        narrow = self.wait(lambda s: s["screen"] == [10, 26] and s.get("title_width", 100) <= 21)
        self.assertEqual(narrow["at"], 5)
        self.assertIn("当前", narrow["rows"][1])
        self.send("\x07")
        self.wait(lambda s: "按键" in s.get("title", ""))
        self.send("\x1b")
        self.wait(lambda s: s.get("at") == 5 and "文件" in s["title"])
        self.send("k")
        self.wait(lambda s: s.get("at") == 4)
        self.send("\x1b")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], self.origin)

    def test_preview_click_and_tab_select_source_characters_by_byte(self):
        self.send(':call setline(5, "a\\t中e\u0301文")\r4G0l:VimrcGoLine\r')
        origin = self.wait(lambda s: "4/40" in s.get("title", ""))
        self.assertEqual(origin["source"][:2], [4, 4])
        self.assertEqual(origin["text"], "a\t中e\u0301文")
        self.assertTrue(origin["source"][3])
        row = next(i for i, line in enumerate(origin["rows"], 1) if "a  中" in line)
        start = origin["rows"][row - 1].index("a")
        self.mouse(origin, row, cell=start + 2)  # second cell of the expanded tab
        tab = self.wait(lambda s: ":5:2▏" in s.get("title", ""))
        self.mouse(tab, row, cell=start + 4)  # second cell of 中, on the selected row
        self.wait(lambda s: ":5:3▏" in s.get("title", ""))
        self.send("\t")
        self.wait(lambda s: ":5:6▏" in s.get("title", ""))
        self.send("\t\t")  # skip the combining accent and stop at the last glyph
        self.wait(lambda s: ":5:9▏" in s.get("title", ""))
        self.send("\x1b[Z")
        selected = self.wait(lambda s: ":5:6▏" in s.get("title", ""))
        self.assertEqual(selected["source"], origin["source"])
        self.mouse(selected, row, cell=start + 7)
        self.mouse(selected, row, cell=start + 7)
        jumped = self.wait(lambda s: "kind" not in s)
        self.assertEqual(jumped["source"], [5, 9, *origin["source"][2:]])
        self.send("\x0f")
        self.wait(lambda s: s["source"] == origin["source"])

    def test_clipped_source_click_and_empty_query_keep_the_live_column(self):
        self.send(':call setline(5, repeat("界", 500) .. "ABC")\r5G$' + ":VimrcGoLine\r")
        preview = self.wait(lambda s: "5/40" in s.get("title", ""))
        self.assertEqual(preview["source"][:2], [5, 1503])
        self.mouse(preview, 1, 65)
        self.wait(lambda s: ":6:1503▏" in s.get("title", ""))
        self.send("\x1bOA")
        restored = self.wait(lambda s: ":5:1503▏" in s.get("title", ""))
        row = next(i for i, line in enumerate(restored["rows"], 1) if "ABC" in line)
        text = restored["rows"][row - 1]
        self.assertIn("…", text)
        cell = text.index("A") + text.count("界")
        self.mouse(restored, row, cell=cell)
        picked = self.wait(lambda s: ":5:1501▏" in s.get("title", ""))
        self.assertEqual(picked["source"], preview["source"])
        self.send("\x1b")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], preview["source"])

    def test_palette_editing_preserves_selection_on_caret_motion(self):
        self.send(" vAfnder\x01\x1bOCi\x1bOB")  # Ctrl-A, Right, insert i, Down
        selected = self.wait(lambda s: "> fi▏nder" in s.get("title", "") and s["at"] == 2)
        self.assertIn("2/2", selected["title"])
        self.send("\x05\x1b[3~")  # Delete at the end has no character to remove
        end = self.wait(lambda s: "> finder▏" in s.get("title", ""))
        self.assertEqual((end["at"], end["rows"]), (selected["at"], selected["rows"]))
        self.send("\r")
        self.assertEqual(self.wait(lambda s: s.get("picked") == "lines")["source"], self.origin)

    def test_action_history_restores_draft_caret_and_selection(self):
        self.send(" vA查文件\r")
        self.wait(lambda s: s["picked"] == "files")
        self.send(" vA没有这个动作\r")
        self.wait(lambda s: "无匹配" in "".join(s.get("rows", [])))
        self.send("\x1b")
        self.wait(lambda s: "kind" not in s)
        self.send(" vAfinder\x1bOB\x1bOD")
        draft = self.wait(lambda s: "finde▏r" in s.get("title", "") and s["at"] == 2)
        self.send(CTRL_UP)
        recalled = self.wait(lambda s: "查文件▏" in s.get("title", ""))
        self.assertIn("历史 1/1", recalled["title"])
        self.assertIn("SimpleFinderFiles", recalled["rows"][0])
        self.send("\x07")
        guide = self.wait(lambda s: "按键" in s.get("title", ""))
        self.assertIn("Ctrl-R/Y 翻历史", guide["rows"])
        self.assertIn("Ctrl-↑↓ 同上", guide["rows"])
        self.send("\x1b")
        self.wait(lambda s: s.get("title") == recalled["title"])
        self.resize(10, 20)
        small = self.wait(lambda s: s["screen"] == [10, 20] and s.get("title_width", 100) <= 15)
        self.assertIn("查文件▏", small["title"])
        self.resize(15, 54)
        self.wait(lambda s: s.get("title") == recalled["title"])
        self.send("\x19")  # Ctrl-Y returns to the draft even without modified arrows
        restored = self.wait(lambda s: s.get("title") == draft["title"])
        self.assertEqual((restored["at"], restored["rows"]), (draft["at"], draft["rows"]))
        self.send("\x12")
        self.wait(lambda s: s.get("title") == recalled["title"])
        self.send(CTRL_DOWN)
        self.wait(lambda s: s.get("title") == draft["title"] and s["at"] == 2)
        self.send("\r")
        self.assertEqual(self.wait(lambda s: s["picked"] == "lines")["source"], self.origin)

    def test_history_resolves_relative_lines_again_and_keeps_edits(self):
        self.send(" vA查文件\r")
        self.wait(lambda s: s["picked"] == "files")
        self.send(" fj:+9:4\r")
        origin = self.wait(lambda s: s["source"][:2] == [10, 4])
        self.send(":VimrcGoLine\r99\r")
        self.wait(lambda s: "行号" in "".join(s.get("rows", [])))
        self.send("\x1b")
        self.wait(lambda s: "kind" not in s)
        self.send(":VimrcGoLine\r17:4\x1bOD")
        draft = self.wait(lambda s: ":17:▏4" in s.get("title", ""))
        self.send(CTRL_UP)
        recalled = self.wait(lambda s: ":+9:4▏" in s.get("title", ""))
        self.assertIn("历史 1/1", recalled["title"])
        self.assertIn("19/40", recalled["title"])
        self.assertEqual(recalled["source"], origin["source"])
        self.send(CTRL_DOWN)
        self.wait(lambda s: s.get("title") == draft["title"])
        self.send(CTRL_UP + "\x1bOB")  # move the preview and start a new draft
        moved = self.wait(lambda s: ":20:4▏" in s.get("title", ""))
        self.assertNotIn("历史", moved["title"])
        self.send(CTRL_UP)
        self.wait(lambda s: s.get("title") == recalled["title"])
        self.send(CTRL_DOWN + "\r")
        self.wait(lambda s: s["source"][:2] == [20, 4])
        self.send(":VimrcGoLine\r9\x12")  # Ctrl-R recalls the last jump
        self.wait(lambda s: "历史 1/2  :20:4▏" in s.get("title", ""))
        self.send("\x19")
        self.wait(lambda s: ":9▏" in s.get("title", ""))

    def test_line_history_limit_deduplication_and_indirect_session(self):
        self.send("".join(f" fj:{i}\r" for i in range(1, 22)))
        self.wait(lambda s: s["source"][0] == 21)
        self.send(" fj:9\r")
        self.wait(lambda s: s["source"][0] == 9)
        self.send(" fj:" + CTRL_UP)
        self.wait(lambda s: "历史 1/20  :9▏" in s.get("title", ""))
        self.send(CTRL_UP * 20)
        oldest = self.wait(lambda s: "历史 20/20" in s.get("title", ""))
        self.assertIn(":2▏", oldest["title"])
        self.send("\x1b")
        self.wait(lambda s: "kind" not in s)
        self.send(":let $TMUX='indirect'\r fj:3" + CTRL_UP + "4")
        indirect = self.wait(lambda s: ":34" in s.get("title", ""))
        self.assertNotIn("历史", indirect["title"])
        self.assertNotIn("▏", indirect["title"])

    def test_wide_query_clicks_and_combining_marks(self):
        self.send(" vA查文错件")
        menu = self.wait(lambda s: "查文错件▏" in s.get("title", "") and "错" in s["border"])
        self.click_title(menu, "错")
        self.wait(lambda s: "查文▏错件" in s.get("title", ""))
        self.send("\x1b[3~")
        found = self.wait(lambda s: "查文▏件" in s.get("title", "") and "错" not in s["border"])
        self.assertIn("SimpleFinderFiles", found["rows"][0])
        self.click_title(found, "件", 1)  # right cell places the caret after the glyph
        self.wait(lambda s: "查文件▏" in s.get("title", ""))
        self.send("\x15find e\u0301文字" + "\x1bOD" * 2 + "\x7f")
        self.wait(lambda s: "> find ▏文字" in s.get("title", ""))
        self.send("\x17")  # Ctrl-W deletes only the preceding word
        self.wait(lambda s: "> ▏文字" in s.get("title", ""))
        self.send("\x1b[1;5C")
        self.wait(lambda s: "> 文字▏" in s.get("title", ""))
        self.send("\x1b")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], self.origin)

    def test_clipped_query_click_tracks_the_original_character_on_resize(self):
        query = "abcdefghij" * 4
        self.send(":set nomore\r vA" + query + "中文")
        self.wait(lambda s: "中文▏" in s.get("title", ""))
        self.resize(9, 20)
        small = self.wait(lambda s: s.get("pos", {}).get("core_width") == 15 and "中" in s["border"])
        self.assertIn("…", small["title"])
        self.assertLessEqual(small["title_width"], 15)
        self.click_title(small, "文")
        self.wait(lambda s: "中▏文" in s.get("title", ""))
        self.resize(8, 12)
        tiny = self.wait(lambda s: s.get("pos", {}).get("core_width") == 7)
        self.assertIn("中▏文", tiny["title"])
        self.assertLessEqual(tiny["title_width"], 7)
        self.resize(35, 110)
        self.wait(lambda s: query + "中▏文" in s.get("title", ""))
        self.send("\x1b")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], self.origin)

    def test_line_command_and_menus_leave_the_source_cursor_visible(self):
        self.send("20Gzzl")  # second wide glyph in the middle of a short terminal
        origin = self.wait(lambda s: s["source"][:2] == [20, 4])
        self.assertGreater(origin["cursor"]["endcol"], origin["cursor"]["col"])

        def check(menu):
            cur, pos = menu["cursor"], menu["pos"]
            self.assertFalse(pos["line"] <= cur["row"] < pos["line"] + pos["height"] and
                             pos["col"] <= cur["endcol"] and
                             cur["col"] < pos["col"] + pos["width"] + pos["scrollbar"], menu)
            self.assertEqual(menu["source"], origin["source"])
            self.assertEqual(menu["caps"], origin["caps"])

        for key, title in ((" fj", "快速导航"), (" vA", "动作面板"), (":VimrcGoLine\r", "20/40")):
            with self.subTest(title=title):
                self.send(key)
                menu = self.wait(lambda s: title in s.get("title", ""))
                check(menu)
                self.send("\x07")
                check(self.wait(lambda s: "按键" in s.get("title", "")))
                self.send("\x07")
                check(self.wait(lambda s: s.get("title") == menu["title"]))
                self.send("\x1b")
                closed = self.wait(lambda s: "kind" not in s)
                self.assertEqual(closed["source"], origin["source"])
                self.assertEqual(closed["caps"], origin["caps"])
        self.send(":VimrcGoLine\r+9:4")
        check(self.wait(lambda s: "29/40" in s.get("title", "")))
        self.send("\r")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"][:2], [29, 4])

    def test_click_title_returns_to_selected_row_and_never_invokes_query_text(self):
        self.resize(30, 110)
        self.wait(lambda s: s["screen"] == [30, 110])
        self.send(" fj\x1bOB")
        menu = self.wait(lambda s: s.get("kind") == "go" and s["at"] == 2 and "帮" in s["border"])
        self.click_title(menu, "帮")
        guide = self.wait(lambda s: "按键" in s.get("title", "") and "返" in s["border"])
        self.click_title(guide, "返")
        restored = self.wait(lambda s: s.get("title") == menu["title"] and "帮" in s["border"])
        self.assertEqual(restored["at"], 2)
        self.click_title(restored, "Esc")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], self.origin)
        self.send(":VimrcActions F1\r")
        actions = self.wait(lambda s: "> F1" in s.get("title", "") and ">" in s["border"])
        self.click_title(actions, "F1")  # the search text, before the real button
        self.send("\x15finder")
        self.wait(lambda s: "finder" in s.get("title", ""))
        self.send("\x1b")
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], self.origin)

    def test_outside_click_waits_for_release_and_swallows_the_whole_gesture(self):
        self.send("20Gzzl vAfinder\x1bOB")
        menu = self.wait(lambda s: s.get("kind") == "actions" and s["at"] == 2)
        self.send("\x1b[<0;2;3M")
        self.assertEqual(self.wait(lambda s: s["mouse"] == [2, 3]).get("title"), menu["title"])
        self.send("\x1b[<32;12;4M\x1b[<0;12;4m\x1bOA")  # drag outside, then Up
        self.wait(lambda s: s.get("kind") == "actions" and s["at"] == 1)
        self.send("\x1b[<0;16;5M")
        self.assertEqual(self.wait(lambda s: s["mouse"] == [16, 5]).get("kind"), "actions")
        self.send("\x1b[<0;16;5m")
        closed = self.wait(lambda s: "kind" not in s)
        self.assertEqual(closed["source"], menu["source"])
        self.assertEqual(closed["picked"], "")

    def test_action_buttons_track_the_selection_and_clear_an_empty_filter(self):
        self.resize(30, 110)
        self.wait(lambda s: s["screen"] == [30, 110])
        self.send(" vAfinder\x1bOB")
        menu = self.wait(lambda s: "^F 收藏" in s.get("title", "") and s["at"] == 2)
        self.click_title(menu, "^F", 6)  # trailing cell of the Chinese label
        pinned = self.wait(lambda s: "^F 取消收藏" in s.get("title", ""))
        self.assertTrue(pinned["rows"][0].startswith("+"))
        self.assertIn("SimpleFinderLines", pinned["rows"][0])
        self.mouse(pinned, 1, 65)
        other = self.wait(lambda s: "^F 收藏" in s.get("title", "") and s["at"] == 2)
        self.mouse(other, 2, 64)
        pinned = self.wait(lambda s: "^F 取消收藏" in s.get("title", "") and s["at"] == 1)
        self.click_title(pinned, "^F", 4)
        unpinned = self.wait(lambda s: "^F 收藏" in s.get("title", "") and s["at"] == 2)
        self.assertFalse(any(row.startswith("+") for row in unpinned["rows"]))
        self.send("zzzzzzzz")
        missing = self.wait(lambda s: "无匹配" in "".join(s.get("rows", [])))
        self.assertNotIn("Enter", missing["title"])
        self.assertNotIn("^F", missing["title"])
        self.click_title(missing, "^U", 5)
        cleared = self.wait(lambda s: "输入搜索" in s.get("title", ""))
        self.assertEqual(cleared["source"], self.origin)
        self.send("SimpleFinderLines")
        action = self.wait(lambda s: "SimpleFinderLines▏" in s.get("title", ""))
        self.click_title(action, "Enter", 9)
        self.assertEqual(self.wait(lambda s: s["picked"] == "lines")["source"], self.origin)

    def test_action_title_drag_cancels_and_clicking_the_query_never_executes(self):
        self.resize(30, 110)
        self.wait(lambda s: s["screen"] == [30, 110])
        self.send(" vAfinder")
        menu = self.wait(lambda s: "finder▏" in s.get("title", ""))
        x = menu["border"].index("E") + 1
        y = menu["pos"]["line"]
        self.send(f"\x1b[<0;{x};{y}M")
        held = self.wait(lambda s: s["mouse"] == [x, y])
        self.assertEqual(held["picked"], "")
        self.send(f"\x1b[<32;{x};{y + 1}M\x1b[<0;{x};{y}m")
        self.send("\x15Enter")
        field = self.wait(lambda s: "> Enter▏" in s.get("title", ""))
        self.click_title(field, "Enter", 2)
        moved = self.wait(lambda s: "> En▏ter" in s.get("title", ""))
        self.assertEqual(moved["picked"], "")
        self.assertEqual(moved["source"], self.origin)

    def test_double_click_on_clear_cannot_execute_the_action_underneath(self):
        self.resize(30, 110)
        self.wait(lambda s: s["screen"] == [30, 110])
        self.send(" vA")
        plain = self.wait(lambda s: "输入搜索" in s.get("title", ""))
        # Spaces keep the catalog (and the popup height) unchanged. Put
        # Clear on the exact cell occupied by Execute after clearing.
        self.send(" ")
        draft = self.wait(lambda s: "^U 清空" in s.get("title", ""))
        self.send(" " * (plain["border"].index("E") - draft["border"].index("^")))
        target = self.wait(lambda s: "^U" in s.get("title", "") and
                           s["border"].index("^") == plain["border"].index("E"))
        self.assertEqual(target["pos"]["line"], plain["pos"]["line"])
        self.click_title(target, "^U")
        self.click_title(target, "^U")
        self.send("finder")
        restored = self.wait(lambda s: s["picked"] or "finder▏" in s.get("title", ""))
        self.assertEqual(restored["picked"], "")
        self.assertEqual(restored["source"], self.origin)

    def test_navigation_title_buttons_open_return_clear_and_jump(self):
        self.resize(30, 110)
        self.wait(lambda s: s["screen"] == [30, 110])
        self.send(" fj")
        menu = self.wait(lambda s: "Enter 打开" in s.get("title", ""))
        index = next(i for i, row in enumerate(menu["rows"], 1) if "跳到行列" in row)
        self.mouse(menu, index)
        chosen = self.wait(lambda s: s.get("at") == index)
        self.click_title(chosen, "Enter", 7)
        preview = self.wait(lambda s: "BS 返回" in s.get("title", ""))
        self.click_title(preview, "BS", 4)
        self.assertEqual(self.wait(lambda s: "Enter 打开" in s.get("title", ""))["at"], index)
        self.send(":99")
        bad = self.wait(lambda s: "^U 清空" in s.get("title", ""))
        self.assertNotIn("Enter", bad["title"])
        self.assertNotIn("^V", bad["title"])
        self.click_title(bad, "^U")
        self.wait(lambda s: "BS 返回" in s.get("title", ""))
        self.send("14:4")
        ready = self.wait(lambda s: ":14:4▏" in s.get("title", ""))
        self.assertEqual(ready["source"], self.origin)
        self.click_title(ready, "Enter", 8)
        self.assertEqual(self.wait(lambda s: "kind" not in s)["source"], [14, 4, *self.origin[2:]])

    def test_line_title_opens_unsaved_text_in_a_split_or_tab(self):
        self.resize(30, 110)
        self.wait(lambda s: s["screen"] == [30, 110])
        self.send("5G0i写\x1b0")
        origin = self.wait(lambda s: s["text"] == "写中文 5" and s["source"][:2] == [5, 1])
        for key, layout, tabs in (("^V", "row", 1), ("^X", "col", 1), ("^T", "leaf", 2)):
            with self.subTest(key=key):
                self.send(" fj:17:4")
                preview = self.wait(lambda s: ":17:4▏" in s.get("title", ""))
                self.click_title(preview, key, 5)
                opened = self.wait(lambda s: "kind" not in s and s["id"] != origin["id"])
                self.assertEqual((opened["layout"], opened["tabs"]), (layout, tabs))
                self.assertEqual(opened["source"], [17, 4, *origin["source"][2:]])
                self.assertEqual(opened["text"], origin["text"])
                self.send(":close\r")
                self.wait(lambda s: s["views"] == origin["views"])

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
