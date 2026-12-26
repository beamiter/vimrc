#!/usr/bin/env python3
"""Hold real SGR drags at the edge of plain Vim in a private PTY."""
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
  let s = {'seq':g:samples, 'size':[&columns, &lines], 'mode':mode(1), 'anchor':[line('v'), col('v')],
        \ 'line':line('.'), 'col':col('.'), 'row':pos.row, 'left':win_screenpos(0)[1],
        \ 'top':line('w0'), 'off':&scrolloff, 'modified':&modified, 'error':v:errmsg,
        \ 'drag':maparg('<LeftDrag>', 'n'), 'release':maparg('<LeftRelease>', 'x'),
        \ 'watching':exists('#jvide_terminal_drag#KeyInputPre'),
        \ 'wrapped':g:wrapped, 'yank':getreg('z'), 'windows':winnr('$'), 'popups':len(popup_list())}
  if s.windows > 1
    let s.win = win_getid()
    let s.mouse = getmousepos()
    let s.last = line('w$')
    let w = getwininfo(s.win)[0]
    let s.first_row = w.winrow
    let s.last_row = w.winrow + w.height - 1
    let s.separator = w.wincol + w.width
    let s.textoff = w.textoff
    let s.peers = map(filter(getwininfo(), {_, p -> p.winid != s.win}),
          \ {_, p -> [p.winid, p.winrow, p.wincol, p.width, p.height, p.topline, p.botline, getcurpos(p.winid)[1:2]]})
  endif
  if exists('g:watch_status_links')
    let s.clickable = has('statusline_click')
    let s.key_input = exists('##KeyInputPre')
    let s.links = get(g:, 'links', [])
    let s.name = expand('%:t')
    let s.bar = join(map(range(1, &columns), {_,c -> screenstring(&lines - 1, c)}), '')
    let s.strip = map(range(1, &columns), {_,c -> screenstring(1, c)})
    let s.hosts = !empty(filter(popup_list(), {_, id -> getwinvar(id, 'jvide_terminals', 0)}))
    let s.history = len(g:vimrc_closed_buffers)
    let panel = get(filter(popup_list(), {_, id -> getwinvar(id, 'vimrc_closed_files', 0)}), 0, 0)
    let s.closed = panel ? getbufline(winbufnr(panel), 1, '$') : []
    if exists('g:watch_arguments')
      let panel = get(filter(popup_list(), {_, id -> getwinvar(id, 'jvide_arguments', 0)}), 0, 0)
      let s.args = panel ? getbufline(winbufnr(panel), 1, '$') : []
      let s.index = argidx()
      let s.argc = argc()
      let s.exported = map(getqflist(), {_, item -> [bufname(item.bufnr), item.lnum, item.col]})
      let s.qfidx = getqflist({'idx':0}).idx
      let s.local = map(getloclist(0), {_, item -> [bufname(item.bufnr), item.lnum, item.col]})
      let s.localidx = getloclist(0, {'idx':0}).idx
      if exists('g:watch_excerpts')
        let s.ends = map(getqflist(), {_, item -> item.end_lnum})
        let s.localends = map(getloclist(0), {_, item -> item.end_lnum})
        let s.copied = getreg('"')
        let s.regtype = getregtype('"')
      endif
      let s.listid = arglistid()
      let s.tabs = tabpagenr('$')
      let s.pending = get(g:, 'jvide_argument_points', {})
    endif
    let peek = get(filter(popup_list(), {_, id -> getwinvar(id, 'vimrc_text_preview', 0)}), 0, 0)
    let s.preview = peek ? getbufline(winbufnr(peek), 1, '$') : []
    if exists('g:watch_preview_colors')
      let s.swatches = []
      let picker = get(filter(popup_list(), {_, id -> getwinvar(id, 'jvide_color_picker', 0)}), 0, 0)
      let s.picker = picker ? getbufline(winbufnr(picker), 1, '$') : []
      let s.copied = getreg('"')
      let s.loaded = bufloaded('text')
    endif
    if peek
      let s.peek_top = getwinvar(peek, 'vimrc_preview_first', 0)
      let s.peek_title = popup_getoptions(peek).title
      let s.peek_panel = popup_getpos(peek)
      let s.marked = ''
      for i in range(1, len(s.preview))
        for mark in prop_list(i, {'bufnr': winbufnr(peek)})
          if exists('g:watch_preview_colors') && mark.type =~# '^JVidePreviewColor'
            call add(s.swatches, strpart(s.preview[i - 1], mark.col - 1, mark.length))
          elseif mark.type ==# 'JVidePickerIncSearch'
            let s.marked = strpart(s.preview[i - 1], mark.col - 1, mark.length)
          endif
        endfor
      endfor
    endif
    if panel
      let s.selected = line('.', panel)
      let s.title = popup_getoptions(panel).title
      let s.panel = popup_getpos(panel)
    endif
    let s.startofline = &startofline
    let s.held = getmousepos().screencol
    let s.idle = get(g:, 'idle_column', 0)
    let s.origin = win_getid()
    let s.text = getline('.')
  endif
  if exists('g:watch_finder')
    let s.results = bufname() ==# 'SimpleFinder' ? getline(4, 5) : []
    let id = get(filter(popup_list(), {_, p -> getwinvar(p, 'simplefinder_preview_owner', 0) == win_getid()}), 0, 0)
    let s.finder_pos = id ? popup_getpos(id) : {}
    let s.finder_title = id ? popup_getoptions(id).title : ''
    let s.finder_rows = id ? getbufline(winbufnr(id), 1, '$') : []
    let s.finder_query = empty(s.results) ? '' : getline(2)
    let s.finder_marks = id ? getmatches(id) : []
    if exists('g:watch_finder_messages')
      let s.finder_messages = execute('messages')
    endif
    let s.finder_note = empty(s.results) ? '' : getline('$')
    if exists('g:watch_finder_colors')
      let s.finder_picker = !empty(filter(popup_list(), {_, p -> getwinvar(p, 'jvide_color_picker', 0)}))
      let s.finder_swatches = []
      for i in range(1, len(s.finder_rows))
        for prop in prop_list(i, {'bufnr': winbufnr(id)})
          if prop.type =~# '^JVideFinderColor'
            let token = strpart(s.finder_rows[i - 1], prop.col - 1, prop.length)
            let y = s.finder_pos.core_line + i - 1
            let x = s.finder_pos.core_col + virtcol([i, prop.col], 0, id) - 1
            let pixels = map(range(3), {_, j -> screenattr(y, x + j)})
            call add(s.finder_swatches, [i, prop.col, token, pixels])
          endif
        endfor
      endfor
    endif
  endif
  call writefile([json_encode(s)], 'state.tmp')
  call rename('state.tmp', 'state.json')
endfunction
autocmd VimEnter * call timer_start(25, function('g:Watch'), {'repeat': -1})
"""


class Drag(unittest.TestCase):
    # Load the real renderer, but observe command dispatch in isolation from
    # the tree daemon and the popup, exercised by --terminal-explorer.
    status_setup = r"""
execute 'set runtimepath^=' .. fnameescape(g:vimrc_root .. '/runtime')
let g:simpleline_auto_enable = 0
let g:simpleline_terminal_ui = 1
let g:simpleline_nerdfont = 0
let g:simpleline_git_enabled = 0
let g:watch_status_links = 1
let g:links = []
runtime plugin/simpleline.vim
call simpleline#Enable()
autocmd VimEnter * command! SimpleTree call add(g:links, ['reveal', expand('%:t')])
autocmd VimEnter * command! SimpleRemoteTreeReveal call add(g:links, ['reveal', expand('%:t')])
autocmd VimEnter * command! VimrcGoLine call add(g:links, ['goto', expand('%:t')])
"""

    file_setup = status_setup + r"""
let g:simpletabline_terminal_ui = 1
let g:simpletabline_padding = 1
let g:simpletabline_superscript_index = 0
set startofline
call writefile(['peer'], 'other')
"""

    idle_setup = r"""
set updatetime=80
autocmd CursorHold * let g:idle_column = getmousepos().screencol
"""

    @contextmanager
    def editor(self, host, local="", lines=None, launch=None, **options):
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
                if launch:
                    argv = launch(home)
                with subprocess.Popen(argv, env=env, cwd=home, stdin=slave, stdout=slave, stderr=slave) as vim:
                    self.vim = vim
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

    def resize(self, width, height=20):
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", height, width, 0, 0))
        os.kill(self.vim.pid, signal.SIGWINCH)
        # A signal arriving during mouse input can leave Vim at the old
        # size even though the PTY has resized. Repeat only the notification
        # until Vim sees the new dimensions. Callers still check the UI.
        notify_at = time.monotonic() + .25

        def resized(state):
            nonlocal notify_at
            if state["size"] == [width, height]:
                return True
            if time.monotonic() >= notify_at:
                os.kill(self.vim.pid, signal.SIGWINCH)
                notify_at = time.monotonic() + .25
            return False

        self.wait(resized)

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

    def split_press(self, command):
        self.send(f":{command}\r70Gzz0")
        pane = self.wait(lambda s: s["windows"] == 2 and s["line"] == 70 and s["row"] > 0)
        self.x = pane["left"] + pane["textoff"] + 11
        self.mouse("down", pane["row"], self.x)
        return self.wait(lambda s: s["mode"] == "n" and s["line"] == 70 and s["col"] == 14)

    def check_split(self, before, after):
        for key in ("win", "peers", "first_row", "last_row", "left", "separator", "off"):
            self.assertEqual(after[key], before[key], key)
        self.assertEqual((after["mode"], after["anchor"], after["modified"]), ("v", [70, 14], 0))
        self.assertTrue(before["first_row"] <= after["row"] <= before["last_row"], after)

    def steady(self):
        # Observe live Vim samples on both sides of the dwell threshold.
        seq = self.wait(lambda _: True)["seq"]
        before = self.wait(lambda s: s["seq"] >= seq + 3)
        self.pump(.44)
        after = self.wait(lambda s: s["seq"] > before["seq"])
        keys = ("mode", "anchor", "line", "col", "row", "top", "off", "modified")
        self.assertEqual([before[k] for k in keys], [after[k] for k in keys])
        return after

    def test_host_button_opens_the_picker_and_respects_a_personal_mapping(self):
        with self.editor("Ember", self.file_setup) as editor:
            if not editor["clickable"]:
                self.skipTest("Vim lacks statusline_click")
            self.send("70Gzz")
            before = self.wait(lambda s: s["line"] == 70 and "终" in s["strip"])
            col = before["strip"].index("终") + 1
            self.mouse("down", 1, col)
            self.mouse("up", 1, col)
            self.wait(lambda s: s["hosts"])
            self.send("\x1b")
            after = self.wait(lambda s: not s["hosts"])
            for field in ("origin", "col", "top", "line", "row", "modified"):
                self.assertEqual(before[field], after[field])
            self.send(":nnoremap <buffer> <Space>vT <Nop>\r:redrawtabline\r")
            self.wait(lambda s: "终" not in s["strip"] and "导" in s["strip"])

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

    def test_popup_and_short_drag_keep_native_behavior(self):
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

    def test_upper_split_stops_at_status_line_and_other_window(self):
        with self.editor("FROST"):
            pane = self.split_press("aboveleft split")
            edge = pane["last_row"]
            self.mouse("drag", edge, self.x)
            held = self.wait(lambda s: s["mode"] == "v" and s["line"] >= pane["last"] + 3)
            self.check_split(pane, held)
            self.assertEqual((held["row"], held["col"]), (edge, 14))
            for row in (edge + 1, edge + 2):
                self.mouse("drag", row, self.x)
                hit = self.wait(lambda s: s["mouse"]["screenrow"] == row)["mouse"]
                if row == edge + 1:
                    self.assertEqual(hit["line"], 0)
                else:
                    self.assertNotEqual(hit["winid"], pane["win"])
                stopped = self.steady()
                self.assertFalse(stopped["watching"])
                self.check_split(pane, stopped)
            self.mouse("up", edge + 2, self.x)

    def test_lower_split_extends_up_and_stops_for_keyboard(self):
        with self.editor("Anvil-kitty"):
            pane = self.split_press("belowright split")
            edge = pane["first_row"]
            self.mouse("drag", edge, self.x)
            held = self.wait(lambda s: s["mode"] == "v" and s["line"] <= pane["top"] - 3)
            self.check_split(pane, held)
            self.assertEqual((held["row"], held["col"]), (edge, 14))
            self.send("3")
            paused = self.steady()
            self.assertFalse(paused["watching"])
            self.send("j")
            self.check_split(pane, self.wait(lambda s: s["line"] == paused["line"] + 3))
            self.mouse("up", edge, self.x)

    def test_right_split_follows_wrapped_chinese_display_rows_until_release(self):
        lines = [f"{i:03d} aaa中文bbbbb\tend" for i in range(1, 201)]
        lines[78] = "中文" * 30
        with self.editor("aether-kitty", lines=lines):
            pane = self.split_press("belowright vsplit")
            edge = pane["last_row"]
            self.mouse("drag", edge, self.x)
            self.wait(lambda s: s["mode"] == "v" and s["line"] >= 81)
            self.mouse("up", edge, self.x)
            end = self.steady()
            self.check_split(pane, end)
            self.assertEqual((end["row"], end["col"]), (edge, 14))
            self.assertGreaterEqual(len(end["wrapped"]), 3)
            self.assertTrue(all(pane["first_row"] <= row <= edge for row in end["wrapped"].values()), end)
            self.assertFalse(end["watching"])

    def test_side_by_side_drag_ignores_gutter_divider_and_neighbor(self):
        with self.editor("Forge"):
            pane = self.split_press("aboveleft vsplit | setlocal number")
            self.assertGreater(pane["textoff"], 0)
            edge = pane["last_row"]
            self.mouse("drag", edge, self.x)
            self.check_split(pane, self.wait(lambda s: s["line"] >= pane["last"] + 2))
            for col in (pane["separator"], pane["separator"] + 12, pane["left"]):
                self.mouse("drag", edge, col)
                self.wait(lambda s: s["mouse"]["screencol"] == col)
                stopped = self.steady()
                self.assertFalse(stopped["watching"])
                self.check_split(pane, stopped)
            self.mouse("up", edge, pane["left"])

    def test_buffer_local_mapping_added_after_startup_owns_split_gesture(self):
        with self.editor("Ember"):
            pane = self.split_press("aboveleft split | xnoremap <buffer> <LeftRelease> <Nop>")
            self.mouse("drag", pane["last_row"], self.x)
            end = self.steady()
            self.check_split(pane, end)
            self.assertEqual((end["release"], end["line"]), ("<Nop>", pane["last"]))
            self.assertFalse(end["watching"])
            self.mouse("up", pane["last_row"], self.x)

    def test_status_click_waits_for_release_and_uses_the_clicked_window(self):
        with self.editor("Forge", self.status_setup) as editor:
            if not editor["clickable"]:
                self.skipTest("Vim lacks statusline click handling")
            self.send(":rightbelow vnew peer | call setline(1, 'second')\r")
            panel = self.wait(lambda s: s["windows"] == 2 and "text" in s["bar"] and "peer" in s["bar"])
            x = panel["bar"].index("text") + 2
            self.mouse("down", 19, x)
            held = self.wait(lambda s: s.get("mouse", {}).get("screencol") == x)
            self.assertFalse(held["links"])
            self.mouse("up", 19, x)
            opened = self.wait(lambda s: s["links"] and s["name"] == "text")
            self.assertEqual(opened["links"], [["reveal", "text"]])
            x = opened["bar"].rindex("1:1") + 2
            self.mouse("down", 19, x)
            self.mouse("up", 19, x)
            target = self.wait(lambda s: len(s["links"]) == 2)
            self.assertEqual(target["links"][-1], ["goto", "peer"])
            self.assertEqual(target["windows"], 2)

    def test_status_drag_resizes_without_dispatch_and_opt_out_is_respected(self):
        with self.editor("Aether-kitty", self.status_setup) as editor:
            if not editor["clickable"]:
                self.skipTest("Vim lacks statusline click handling")
            self.send(":aboveleft split\r")
            top = self.wait(lambda s: s["windows"] == 2 and "text" in s["bar"])
            boundary = top["last_row"] + 1
            self.mouse("down", boundary, top["bar"].index("text") + 1)
            self.mouse("drag", boundary + 2, top["bar"].index("text") + 1)
            self.mouse("up", boundary + 2, top["bar"].index("text") + 1)
            resized = self.wait(lambda s: s["last_row"] == top["last_row"] + 2)
            self.assertFalse(resized["links"])
            self.send(":let g:simpleline_clickable=0 | redrawstatus!\r")
            self.pump(.12)
            self.mouse("down", 19, resized["bar"].index("text") + 1)
            self.mouse("up", 19, resized["bar"].index("text") + 1)
            self.send("5G")
            self.assertFalse(self.wait(lambda s: s["line"] == 5)["links"])

    def test_idle_while_pressed_keeps_the_click_but_a_key_cancels_it(self):
        with self.editor("Frost", self.file_setup + self.idle_setup) as editor:
            if not editor["clickable"] or not editor["key_input"]:
                self.skipTest("Vim lacks statusline_click or KeyInputPre")
            self.send(":badd other\r")
            ready = self.wait(lambda s: "×" in s["strip"] and "text" in s["bar"])
            path = ready["bar"].index("text") + 2
            self.mouse("down", 19, path)
            # Wait for a real CursorHold instead of approximating 'updatetime'.
            held = self.wait(lambda s: s["idle"] == path)
            self.assertFalse(held["links"])
            self.mouse("up", 19, path)
            clicked = self.wait(lambda s: s["links"])
            self.assertEqual(clicked["links"], [["reveal", "text"]])
            # A busy host may flush two whole clicks in one PTY write.
            position = clicked["bar"].index("1:1") + 1
            self.send("".join(f"\x1b[<0;{x};19M\x1b[<0;{x};19m" for x in (position, path)))
            burst = self.wait(lambda s: len(s["links"]) >= 3)
            self.assertEqual(burst["links"][1:], [["goto", "text"], ["reveal", "text"]])
            close = clicked["strip"].index("×") + 1
            self.mouse("down", 1, close)
            self.assertTrue(self.wait(lambda s: s["idle"] == close)["watching"])
            self.send("j")
            self.mouse("up", 1, close)
            self.send(":let @z = 'done'\r")
            cancelled = self.wait(lambda s: s["yank"] == "done")
            self.assertEqual((cancelled["name"], cancelled["history"]), ("text", 0))
            self.assertFalse(cancelled["watching"])

    def test_file_controls_wait_for_release_and_restore_the_view(self):
        with self.editor("Anvil", self.file_setup) as editor:
            if not editor["clickable"]:
                self.skipTest("Vim lacks statusline click handling")
            self.send(":badd other\r80Gzt08l")
            before = self.wait(lambda s: s["line"] == 80 and s["col"] == 11 and "×" in s["strip"])
            self.assertIn("中文", before["text"])
            col = before["strip"].index("×") + 1
            self.mouse("down", 1, col)
            held = self.wait(lambda s: s["held"] == col and s["watching"])
            self.assertEqual((held["name"], held["history"]), ("text", 0))
            self.mouse("drag", 1, col + 4)
            self.mouse("up", 1, col + 4)
            cancelled = self.wait(lambda s: not s["watching"] and s["held"] == col + 4)
            self.assertEqual((cancelled["history"], cancelled["name"]), (0, "text"))
            # A second press within 'mousetime' is a double-click, which
            # must not close another file under the same pointer.
            self.pump(.55)
            self.mouse("down", 1, col)
            self.mouse("up", 1, col)
            closed = self.wait(lambda s: s["name"] == "other" and "重" in s["strip"])
            self.assertEqual((closed["history"], closed["origin"]), (1, before["origin"]))
            self.assertNotIn("×", closed["strip"])
            reopen = closed["strip"].index("重") + 1
            self.mouse("down", 1, reopen)
            self.mouse("up", 1, reopen)
            restored = self.wait(lambda s: s["name"] == "text" and s["history"] == 0)
            for field in ("origin", "col", "top", "line", "row", "text", "strip"):
                self.assertEqual(restored[field], before[field], field)
            self.send("A!\x1b")
            dirty = self.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.assertNotIn("×", dirty["strip"])
            self.assertIn("+", dirty["strip"])

    def test_buffer_switch_keeps_chinese_position_and_user_options(self):
        with self.editor("Frost", self.file_setup) as editor:
            self.send(":badd other\r90Gzt08l")
            before = self.wait(lambda s: s["line"] == 90 and s["col"] == 11)
            self.send(" bn")
            self.wait(lambda s: s["name"] == "other")
            self.send(" bk")
            back = self.wait(lambda s: s["name"] == "text")
            for field in ("line", "top", "col", "row", "startofline"):
                self.assertEqual(back[field], before[field], field)
            self.send(" bl")
            peer = self.wait(lambda s: s["name"] == "other")
            if not editor["clickable"]:
                self.send(" bl")
            else:
                col = "".join(peer["strip"]).index("text") + 1
                self.mouse("down", 1, col)
                self.mouse("up", 1, col)
            restored = self.wait(lambda s: s["name"] == "text")
            self.assertEqual((restored["top"], restored["col"]), (before["top"], before["col"]))
            self.send("G")
            self.assertEqual(self.wait(lambda s: s["line"] == 200)["col"], 1)
            self.send(":let g:simpletabline_file_buttons=0 | redrawtabline\r")
            self.wait(lambda s: "×" not in s["strip"])

    def test_single_file_cycle_does_not_restore_an_old_position(self):
        with self.editor("Anvil", self.file_setup):
            self.send(":badd other\r80Gzt08l bn")
            self.wait(lambda s: s["name"] == "other")
            self.send(" bk")
            self.wait(lambda s: s["name"] == "text" and s["line"] == 80)
            self.send(":bdelete other\r123Gzz03l")
            moved = self.wait(lambda s: s["line"] == 123 and s["col"] == 4)
            for key in ("bn", "bk"):
                # A register change proves Vim has processed the mapping, even
                # though no visible part of the editor should have changed.
                self.send(f" {key}:let @z = '{key}'\r")
                cycled = self.wait(lambda s: s["yank"] == key)
                for field in ("origin", "line", "col", "top", "row"):
                    self.assertEqual(cycled[field], moved[field], (key, field))

    def test_each_split_remembers_its_view_of_the_same_file(self):
        with self.editor("Forge", self.file_setup) as initial:
            self.send(":badd other\r80Gzt08l")
            self.wait(lambda s: s["line"] == 80 and s["col"] == 11)
            self.send(":vsplit\r123Gzt07l")
            other = self.wait(lambda s: s["windows"] == 2 and s["line"] == 123 and s["col"] == 8)
            self.assertNotEqual(initial["origin"], other["origin"])
            for window, line in ((other["origin"], 123), (initial["origin"], 80)):
                if window == initial["origin"]:
                    self.send("\x17w")  # CTRL-W w
                before = self.wait(lambda s: s["origin"] == window and s["line"] == line)
                self.send(" bn")
                self.wait(lambda s: s["name"] == "other")
                self.send(" bk")
                back = self.wait(lambda s: s["name"] == "text")
                for field in ("origin", "line", "col", "top", "row", "peers"):
                    self.assertEqual(back[field], before[field], field)

    def test_finder_wheel_and_double_click_return_to_the_live_editor(self):
        setup = self.file_setup + self.idle_setup + """
runtime plugin/simplefinder.vim
let g:watch_finder = 1
set mousetime=1000
"""
        for host in ("Anvil", "Forge-kitty", "Ember", "Frost", "Aether-kitty"):
            with self.subTest(host=host), self.editor(host, setup) as initial:
                if not initial["key_input"]:
                    self.skipTest("Finder click handling requires KeyInputPre")
                self.send("80G0i改\x1b08l:vsplit other\r")
                peer = self.wait(lambda s: s["windows"] == 2 and s["name"] == "other")
                self.send(" fj%")
                menu = self.wait(lambda s: len(s["results"]) == 2 and s["results"][0].startswith("▸"))
                row = menu["first_row"] + 3
                x = menu["left"] + 4
                self.send(f"\x1b[<65;{x + 1};{row}M")
                self.wait(lambda s: s["results"] and s["results"][1].startswith("▸"))
                target = next(i for i, text in enumerate(menu["results"]) if "text" in text)
                self.mouse("down", row + target, x)
                self.wait(lambda s: s["idle"] == x)
                self.mouse("up", row + target, x)
                self.wait(lambda s: s["results"] and s["results"][target].startswith("▸")
                          and s["mouse"]["screenrow"] == row + target)
                self.mouse("down", row + target, x)
                self.pump(.08)
                self.assertEqual(json.loads(self.state.read_text())["origin"], menu["origin"])
                self.mouse("up", row + target, x)
                back = self.wait(lambda s: not s["results"] and s["windows"] == 2)
                self.assertEqual(back["origin"], initial["origin"])
                self.assertEqual(back["peers"][0][0], peer["origin"])
                self.assertEqual([back["line"], back["col"]], peer["peers"][0][-1])
                self.assertTrue(back["modified"] and back["text"].startswith("改"))

    def test_finder_preview_scroll_and_recenter_preserve_search_and_editor(self):
        setup = self.file_setup + self.idle_setup + """
runtime plugin/simplefinder.vim
let g:watch_finder = 1
let g:simplefinder_preview = 1
set mousetime=40
"""
        for host in ("Anvil", "Forge-kitty", "Ember", "Frost", "Aether-kitty"):
            with self.subTest(host=host), self.editor(host, setup) as initial:
                if not initial["key_input"]:
                    self.skipTest("Finder title clicks require KeyInputPre")
                self.send("80G0i改\x1b08l:SimpleFinderBuffers text\r")
                menu = self.wait(lambda s: "80:11 [+]" in s["finder_title"])
                pos = menu["finder_pos"]
                x, y = pos["core_col"] + 4, pos["core_line"] + 2
                first = int(menu["finder_rows"][0][:3])
                height = len(menu["finder_rows"])
                self.assertIn(f"{first}–{first+height-1}/200", menu["finder_title"])
                self.assertTrue(any("改080" in line for line in menu["finder_rows"]))
                self.send(f"\x1b[<65;{x};{y}M" * 9)
                scrolled = self.wait(lambda s: s["finder_rows"] and s["finder_rows"][0].startswith(f"{first+9:03d}"))
                self.assertIn("↑", scrolled["finder_title"])
                self.assertFalse(any("改080" in line for line in scrolled["finder_rows"]))
                # The press itself must not change the preview. Releasing in
                # a different cell cancels it, including after CursorHold.
                self.mouse("down", pos["line"], x + 1)
                held = self.wait(lambda s: s["idle"] == x + 1)
                self.assertEqual(held["finder_title"], scrolled["finder_title"])
                self.mouse("up", pos["line"], x + 2)
                self.pump(.08)
                self.send(f"\x1b[<64;{x};{y}M")
                up = self.wait(lambda s: s["finder_rows"] and s["finder_rows"][0].startswith(f"{first+8:03d}"))
                self.mouse("down", pos["line"], x)
                self.wait(lambda s: s["idle"] == x and s["mouse"]["screenrow"] == pos["line"])
                self.mouse("up", pos["line"], x)
                restored = self.wait(lambda s: s["finder_title"] == menu["finder_title"])
                self.assertEqual(restored["finder_rows"], menu["finder_rows"])
                for state in (scrolled, up, restored):
                    for key in ("win", "peers", "finder_query", "results", "line", "col"):
                        self.assertEqual(state[key], menu[key], key)
                self.send("\r")
                source = self.wait(lambda s: not s["finder_pos"] and s["windows"] == 1)
                self.assertEqual((source["origin"], source["line"], source["col"]),
                                 (initial["origin"], 80, 11))
                self.assertTrue(source["modified"] and source["text"].startswith("改080"))

    finder_setup = file_setup + """
runtime plugin/simplefinder.vim
let g:watch_finder = 1
let g:simplefinder_preview = 1
"""

    def test_finder_preview_select_scroll_reset_and_split(self):
        for host in ("Anvil", "Forge-kitty", "Ember", "Frost", "Aether-kitty"):
            with self.subTest(host=host), self.editor(host, self.finder_setup) as initial:
                if not initial["key_input"]:
                    self.skipTest("Finder preview clicks require KeyInputPre")
                self.send("80G0i改\x1b08l:SimpleFinderBuffers text\r")
                menu = self.wait(lambda s: "80:11 [+]" in s["finder_title"])
                pos = menu["finder_pos"]
                offset = menu["finder_rows"].index(self.source[80])
                y = pos["core_line"] + offset
                x = pos["core_col"] + 10  # Right cell of 文 in “081 aaa中文”.
                self.mouse("down", y, x)
                self.mouse("up", y, x)
                picked = self.wait(lambda s: "选中 81:11" in s["finder_title"])
                self.assertTrue(any(m.get("pos1") == [offset + 1, 11, 3] for m in picked["finder_marks"]))
                self.send(f"\x1b[<65;{x};{y}M")
                down = self.wait(lambda s: s["finder_rows"] and s["finder_rows"][0] == menu["finder_rows"][1])
                self.assertIn("选中 81:11", down["finder_title"])
                self.mouse("down", pos["line"], x)
                self.mouse("up", pos["line"], x)
                reset = self.wait(lambda s: s["finder_title"] == menu["finder_title"])
                self.assertEqual(reset["finder_rows"], menu["finder_rows"])
                for state in (picked, down, reset):
                    for key in ("win", "peers", "finder_query", "results", "line", "col"):
                        self.assertEqual(state[key], menu[key], key)
                self.mouse("down", y, x)
                self.mouse("up", y, x)
                self.wait(lambda s: "选中 81:11" in s["finder_title"])
                self.send("\x16")
                split = self.wait(lambda s: not s["results"] and s["windows"] == 2)
                self.assertEqual((split["name"], split["line"], split["col"]), ("text", 81, 11))
                self.assertTrue(split["modified"])
                self.assertEqual(split["peers"][0][0], initial["origin"])
                self.assertEqual(split["peers"][0][-1], [80, 11])

    def test_finder_preview_clipped_line_click_and_combining_double_click(self):
        lines = [f"{i:03d} text" for i in range(1, 101)]
        lines[79] = "a" * 180 + "中文"
        lines[80] = "\t中e\u0301文"
        lines[81] = "a" * 31 + "中文"
        lines[82] = "a" * 30 + "中"
        with self.editor("Ember", self.finder_setup, lines=lines) as initial:
            if not initial["key_input"]:
                self.skipTest("Finder preview clicks require KeyInputPre")
            self.send(":SimpleFinderFiles :80:184\r")
            menu = self.wait(lambda s: "80:184" in s["finder_title"])
            pos = menu["finder_pos"]
            offset = next(i for i, line in enumerate(menu["finder_rows"]) if line.startswith("…"))
            y = pos["core_line"] + offset
            x = pos["core_col"]
            edge = x + pos["core_width"] - 1
            self.assertEqual(pos["core_width"], 32)
            self.mouse("down", y + 2, edge)  # Vim's truncation marker.
            self.mouse("up", y + 2, edge)
            self.pump(.1)
            self.assertEqual(json.loads(self.state.read_text())["finder_title"], menu["finder_title"])
            self.mouse("down", y, x)  # A clipped prefix is not a source character.
            self.mouse("up", y, x)
            self.pump(.1)
            self.assertEqual(json.loads(self.state.read_text())["finder_title"], menu["finder_title"])
            cell = x + menu["finder_rows"][offset].index("中")
            self.mouse("down", y, cell)
            self.mouse("up", y, cell)
            picked = self.wait(lambda s: "选中 80:181" in s["finder_title"])
            self.assertEqual(picked["finder_rows"], menu["finder_rows"])
            self.mouse("down", y + 1, x + 20)  # Empty space on the right.
            self.mouse("up", y + 1, x + 20)
            self.pump(.1)
            self.assertEqual(json.loads(self.state.read_text())["finder_title"], picked["finder_title"])
            self.mouse("down", y + 3, edge)  # Right half of the final 中.
            self.mouse("up", y + 3, edge)
            self.wait(lambda s: "选中 83:31" in s["finder_title"])
            for _ in range(2):
                self.mouse("down", y + 1, x + 10)  # Tab, then 中, then é.
                self.mouse("up", y + 1, x + 10)
            opened = self.wait(lambda s: not s["results"])
            self.assertEqual((opened["line"], opened["col"]), (81, 5))

    def test_finder_preview_disk_rewrite_does_not_open_an_old_position(self):
        with self.editor("Anvil", self.finder_setup) as initial:
            if not initial["key_input"]:
                self.skipTest("Finder preview clicks require KeyInputPre")
            self.send(":badd other\r:SimpleFinderBuffers other\r")
            menu = self.wait(lambda s: s["finder_rows"] == ["peer"])
            pos = menu["finder_pos"]
            x, y = pos["core_col"] + 2, pos["core_line"]
            self.mouse("down", y, x)
            self.mouse("up", y, x)
            self.wait(lambda s: "选中 1:3" in s["finder_title"])
            path = self.state.parent / "other"
            stamp = path.stat()
            path.write_text("zero\n")
            os.utime(path, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            self.send("\r")
            stale = self.wait(lambda s: "重新预览" in s["finder_note"])
            self.assertEqual(stale["win"], menu["win"])
            self.assertEqual(stale["finder_rows"], ["zero"])
            self.assertNotIn("选中", stale["finder_title"])
            self.mouse("down", y, x - 1)
            self.mouse("up", y, x - 1)
            self.wait(lambda s: "选中 1:2" in s["finder_title"])
            self.send("\r")
            opened = self.wait(lambda s: s["name"] == "other")
            self.assertEqual((opened["origin"], opened["text"], opened["col"]), (initial["origin"], "zero", 2))

    def test_finder_preview_rechecks_context_across_enter_hooks(self):
        setup = self.finder_setup + "call writefile(['first', '  call()'], 'other')\n"
        for expected, hook in (
            ("text", "BufEnter text ++once call writefile(['later', '  call()'], 'other')"),
            ("other", "BufWinEnter other ++once call setline(1, 'later')"),
        ):
            config = setup + "autocmd BufEnter SimpleFinder autocmd " + hook
            with self.subTest(target=expected), self.editor("Frost", config) as initial:
                if not initial["key_input"]:
                    self.skipTest("Finder preview clicks require KeyInputPre")
                self.send(":badd other\r:SimpleFinderBuffers other\r")
                menu = self.wait(lambda s: s["finder_rows"] == ["first", "  call()"])
                pos = menu["finder_pos"]
                for action in ("down", "up"):
                    self.mouse(action, pos["core_line"] + 1, pos["core_col"] + 3)
                self.wait(lambda s: "选中 2:4" in s["finder_title"])
                self.send("\r")
                end = self.wait(lambda s: not s["results"])
                self.assertEqual((end["name"], end["line"], end["col"]), (expected, 1, 1))
                if expected == "text":
                    self.assertEqual((self.state.parent / "other").read_text(), "later\n  call()\n")
                else:
                    self.assertEqual((end["text"], end["modified"]), ("later", 1))

    def test_finder_preview_respects_user_mouse_mappings(self):
        setup = self.file_setup + """
runtime plugin/simplefinder.vim
let g:watch_finder = 1
let g:simplefinder_preview = 1
nnoremap <silent> <ScrollWheelDown> <Cmd>call setreg('z', 'wheel')<CR>
nnoremap <silent> <LeftMouse> <Cmd>call setreg('z', 'click')<CR>
"""
        with self.editor("Frost", setup):
            self.send("80G:SimpleFinderBuffers text\r")
            self.wait(lambda s: s["finder_pos"])
            self.send("\x1b[6~")  # PageDown still scrolls the preview.
            page = self.wait(lambda s: "↑" in s["finder_title"])
            pos = page["finder_pos"]
            x = pos["core_col"] + 3
            self.send(f"\x1b[<65;{x};{pos['core_line']}M")
            wheel = self.wait(lambda s: s["yank"] == "wheel")
            self.mouse("down", pos["line"], x)
            self.mouse("up", pos["line"], x)
            click = self.wait(lambda s: s["yank"] == "click")
            for state in (wheel, click):
                self.assertEqual(state["finder_rows"], page["finder_rows"])
            self.send("zzz")
            self.wait(lambda s: "textzzz" in s["finder_query"] and not s["finder_pos"])

    def test_closed_files_pick_older_view_or_cancel_from_bar(self):
        with self.editor("Anvil", self.file_setup) as editor:
            if not editor["clickable"]:
                self.skipTest("Vim lacks statusline click handling")
            self.send(":badd other\r80Gzt08l")
            first = self.wait(lambda s: s["line"] == 80 and s["col"] == 11)
            self.send(" bd")
            self.wait(lambda s: s["name"] == "other" and s["history"] == 1)
            self.send(" bd")
            blank = self.wait(lambda s: s["history"] == 2 and "历" in s["strip"])
            cell = blank["strip"].index("历") + 1
            self.mouse("down", 1, cell)
            self.mouse("up", 1, cell)
            menu = self.wait(lambda s: len(s["closed"]) == 2)
            self.assertIn("最近关闭", menu["title"])
            self.assertIn("other", menu["closed"][0])
            self.assertRegex(menu["closed"][1], r"text +80:11$")
            panel = menu["panel"]
            self.mouse("down", panel["core_line"] + 1, panel["core_col"] + 4)
            self.mouse("up", panel["core_line"] + 1, panel["core_col"] + 4)
            self.wait(lambda s: s.get("selected") == 2)
            self.send("\x1b")
            back = self.wait(lambda s: not s["closed"])
            self.assertEqual((back["origin"], back["name"], back["history"]), (first["origin"], "", 2))
            self.send(" vA最近关闭\r")
            self.wait(lambda s: len(s["closed"]) == 2)
            self.send("tex")
            self.wait(lambda s: len(s["closed"]) == 1 and "text" in s["closed"][0])
            self.send("\r")
            restored = self.wait(lambda s: s["name"] == "text" and s["history"] == 1 and not s["closed"])
            for field in ("origin", "line", "col", "row", "top", "text"):
                self.assertEqual(restored[field], first[field], field)
            self.send(" bR")
            self.wait(lambda s: s["name"] == "other" and not s["history"])

    def test_closed_files_missing_and_chinese_paths(self):
        with self.editor("Frost", self.file_setup):
            self.send(":call mkdir('文档') | call writefile(['中文'], '文档/位置.txt')\r"
                      ":edit 文档/位置.txt\rl bd")
            self.wait(lambda s: s["name"] == "text" and s["history"] == 1)
            self.send(":badd other\r bd")
            self.wait(lambda s: s["name"] == "other" and s["history"] == 2)
            self.send(":call delete('text')\r bh")
            menu = self.wait(lambda s: len(s["closed"]) == 2)
            self.assertIn("缺失", menu["closed"][0])
            self.send("\r\x04")  # unavailable file stays in the list until Ctrl-D
            self.wait(lambda s: s["history"] == 1 and len(s["closed"]) == 1)
            self.send("位置 文档")
            filtered = self.wait(lambda s: "位置 文档" in s.get("title", ""))
            self.assertIn("文档/位置.txt", filtered["closed"][0])
            self.send("\r")
            actual = self.wait(lambda s: s["name"] == "位置.txt" and not s["closed"])
            self.assertEqual((actual["col"], actual["text"], actual["history"]), (4, "中文", 0))

    def test_closed_files_preview_keeps_query_focus_and_exact_byte(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.editor(host, self.file_setup) as editor:
                self.send(":badd other\r80G07l bd")
                source = self.wait(lambda s: s["name"] == "other" and s["history"] == 1)
                self.send(" bhtex")
                menu = self.wait(lambda s: "tex" in s.get("title", ""))
                self.assertIn("Ctrl-L 预览", menu["title"])
                self.send("\x0c")
                peek = self.wait(lambda s: "80:8" in s.get("peek_title", ""))
                self.assertEqual(peek["marked"], "中")
                self.assertTrue(any("080 aaa中文" in row for row in peek["preview"]))
                self.send("j")
                lower = self.wait(lambda s: s.get("peek_top") == peek["peek_top"] + 1)
                for key in ("origin", "windows", "top", "line", "col", "name", "history", "text"):
                    self.assertEqual(lower[key], source[key], key)
                self.send(".")
                self.wait(lambda s: s.get("peek_top") == peek["peek_top"])
                self.send("\x1b")
                restored = self.wait(lambda s: not s["preview"] and s["closed"])
                for key in ("title", "selected", "closed", "history", "origin"):
                    self.assertEqual(restored[key], menu[key], key)
                # The hint is a button. Clicking the Chinese part must not
                # change the query or move the underlying editor cursor.
                frame = restored["panel"]
                cell = frame["col"] + 1 + sum(2 if ord(c) > 127 and c != "▏" else 1
                                             for c in restored["title"].split("预览")[0])
                self.mouse("down", frame["line"], cell)
                self.mouse("up", frame["line"], cell)
                self.wait(lambda s: "80:8" in s.get("peek_title", ""))
                self.send("\r")
                accepted = self.wait(lambda s: s["name"] == "text" and not s["popups"])
                self.assertEqual((accepted["origin"], accepted["line"], accepted["col"], accepted["history"]),
                                 (editor["origin"], 80, 8, 0))

    def test_closed_files_split_keeps_unsaved_source(self):
        for key, vertical in (("\x16", True), ("\x18", False)):
            with self.subTest(vertical=vertical), self.editor("Frost", self.file_setup):
                self.send(":badd other\r80G07l bd")
                self.wait(lambda s: s["name"] == "other")
                self.send("A draft\x1b")
                source = self.wait(lambda s: s["mode"] == "n" and s["modified"])
                self.send(" bh" + key)
                split = self.wait(lambda s: s["name"] == "text" and s["windows"] == 2 and not s["closed"])
                self.assertEqual((split["line"], split["col"], split["history"]), (80, 8, 0))
                self.assertEqual(split["peers"][0][0], source["origin"])
                self.assertEqual(split["left"] > 1, vertical)
                self.send("\x17w")
                back = self.wait(lambda s: s["origin"] == source["origin"])
                for field in ("line", "col", "text", "modified", "name"):
                    self.assertEqual(back[field], source[field], field)

    def test_closed_files_keep_parent_names_visible_on_resize(self):
        with self.editor("Aether", self.file_setup):
            for parent in ("src", "tests"):
                path = parent + "/项目_account_settings.txt"
                self.send(f":call mkdir('{parent}') | call writefile(['test'], '{path}')\r"
                          f":edit {path}\r bd")
                self.wait(lambda s: s["name"] == "text" and s["history"] == (1 if parent == "src" else 2))
            self.send(" bh\x1bOB")
            self.wait(lambda s: s.get("selected") == 2)
            for width in (30, 22, 18):
                self.resize(width)
                menu = self.wait(lambda s: s.get("panel", {}).get("core_width") == width - 5)
                self.assertTrue(menu["closed"][0].startswith("tes"), menu["closed"])
                self.assertTrue(menu["closed"][1].startswith("src"), menu["closed"])
                self.assertEqual(menu["selected"], 2)
            self.send("\x1b")
            self.wait(lambda s: not s["closed"] and s["name"] == "text")

    def test_closed_files_reuse_a_newer_unsaved_split(self):
        # Vim's bufnr(pattern) can confuse the two filenames. Wiping the
        # buffer also prevents reusing the number from the close record.
        with self.editor("Forge", self.file_setup):
            self.send(":saveas data1.txt\r:execute 'saveas ' . fnameescape('data[1].txt')\r bd")
            self.wait(lambda s: s["name"] == "data1.txt" and s["history"] == 1)
            self.send(":execute 'bwipeout ' . fnameescape('data[1].txt')\r"
                      ":execute 'vsplit ' . fnameescape('data[1].txt')\r123GztA!\x1b")
            live = self.wait(lambda s: s["modified"] and s["line"] == 123 and s["mode"] == "n")
            self.send("\x17w bh")
            self.wait(lambda s: s["name"] == "data1.txt" and s["closed"] and "已打开" in s["closed"][0])
            self.send("\r")
            restored = self.wait(lambda s: s["name"] == "data[1].txt" and not s["history"] and not s["closed"])
            for field in ("origin", "line", "col", "top", "text", "windows", "modified"):
                self.assertEqual(restored[field], live[field], field)

    def test_reopen_button_does_not_offer_to_replace_a_plugin_window(self):
        with self.editor("Ember", self.file_setup) as editor:
            if not editor["clickable"]:
                self.skipTest("Vim lacks statusline click handling")
            self.send(":badd other\r bd")
            self.wait(lambda s: s["name"] == "other" and "重" in s["strip"])
            self.send(":new | setlocal buftype=nofile bufhidden=wipe nobuflisted filetype=custom"
                      " | redrawtabline\r")
            panel = self.wait(lambda s: s["windows"] == 2 and s["name"] == "")
            self.assertNotIn("重", panel["strip"])
            self.assertNotIn("×", panel["strip"])
            self.send("\x17w")
            active = self.wait(lambda s: s["name"] == "other" and "重" in s["strip"])
            self.assertEqual((active["origin"], active["history"]), (editor["origin"], 1))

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
