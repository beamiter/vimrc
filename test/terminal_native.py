#!/usr/bin/env python3
"""Drive JVide through a real host window, Vim, PTY and test runner.

Run e.g. python3 -B test/terminal_native.py forge --output /tmp/jvide-forge-check
Requires a matching local host, Vim 9.1+ and, for test runner checks, pytest. Direct actions also
use Git and a built JVide daemon. --calls uses the daemon and Pyright. X11 uses Xvfb,
dbus-run-session, xdotool and ImageMagick import. Wayland uses headless
Sway, dbus-daemon, wtype and grim. --terminal opens an ordinary shell and
checks both vim and jvide without needing the IDE, Pyright or pytest. The
Aether shell check uses ps. On all five hosts, --terminal-light exercises
light palette handoff and the shell chooser without mouse fixtures. On
Wayland with a recent Vim it also uses a second window to verify focus
and background replies from the real pane.
Add --input-fixtures with native-pointer and
install ImageMagick to check terminal mouse selection on Wayland.
Combine --terminal with --wayland --input-fixtures DIR for mouse selection.
Add --terminal-motion to exercise a finger flick, a reversal and held edge selection.
Add --terminal-splits to scroll an inactive split and drag past its bottom edge.
Add --terminal-ime to check preedit, candidate positioning and commit.
Use --terminal-colors separately with --terminal --wayland --input-fixtures DIR
to check live colors, hover, click, drag, picker buttons and undo.
Use --terminal-ui separately with --terminal --wayland --input-fixtures DIR
to exercise two same-named files, the buffer bar and both navigation menus.
Use --terminal-explorer instead to browse SimpleTree, compare previews from
the tree, open buffers and closed files, and click a line preview.
Use --terminal-picker-ui to click title buttons, scroll a buffer preview
and select code from the tree. Use --terminal-preview-search to search
inside a tree preview, pick a location in the buffer list and navigate
between closed files. Use --terminal-preview-browse to carry a search
between files, jump by word and enlarge a Finder preview. Use
--terminal-preview-jump to locate a byte in a preview, open a new Vim
tab and transfer a location to Finder. Use --terminal-preview-colors to
check swatches in tree and Finder previews, copying and editing a color.
These UI scenarios require a Vim with has('statusline_click'). The tree
also requires the built JVide daemon.
For --input-fixtures, supply the directory
built by jterm_core/crates/jterm_gtk_view/tests/build-wayland-fixtures.sh
and install ImageMagick convert. Aether's picker checks also use pyatspi
and, on X11, xprop. Uses neither the current display nor user state.
"""
import argparse
import contextlib
import json
import os
import re
import select
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HOSTS = ("anvil", "forge", "ember", "frost", "aether")
WAYLAND_SIZE = (1440, 900)
SOURCE = '''"""Discounts are calculated from the original price."""


def price(total, discount):
    return total - discount


def test_control():
    raise AssertionError("A focused run must skip this test")


def test_discount():
    assert price(20, 5) == 16
'''
DEBUG_SOURCE = SOURCE.replace("    return total - discount\n\n",
                              "    total -= discount\n    return total\n").replace(
    "    assert price(20, 5)", '    total, discount = 20, 5\n    cart = {"sku": "tea", "count": 3}\n'
    '    assert price(total, discount)')
COLOR_SOURCE = """# 界面配色 · 订单状态

ACCENT = 0x38bdf8
SURFACE = 0x18263b
OVERLAY = 0x8094a3b8

STATUS = {
    "待付款": "#fbbf24",
    "已发货": "rgb(167, 139, 250)",
    "已签收": "hsl(168 76% 42%)",
    "已退款": "#f87171",
}

CHART = ["#fb7", "#5eead4", "#818cf8", "#f9a8d4"]
SHADOW = "rgba(8, 16, 32, 0.5)"
BORDER = "#b3e1f580"
"""
UI_SOURCE = '''from dataclasses import dataclass

@dataclass(frozen=True)
class Item:
    """一行购物清单，单价按分计算。"""
    name: str
    price: int
    qty: int = 1

    def subtotal(self):
        return self.price * self.qty


def total(items, discount=0):
    """优惠抵扣后，应付不低于零。"""
    amount = sum(
        item.subtotal() for item in items
    )
    return max(0, amount - discount)


def receipt(items, discount=0):
    for item in items:
        yield f"{item.name} × {item.qty}"
    due = total(items, discount)
    yield f"应付 {due / 100:.2f} 元"
'''
UI_TESTS = '''from src.cart import Item, total


def test_empty_cart():
    assert total([]) == 0


def test_quantity():
    tea = Item("乌龙茶", 2800, 2)
    assert tea.subtotal() == 5600
    assert total([tea]) == 5600


def test_coupon():
    """优惠券在合计后扣除。"""
    goods = [
        Item("龙井茶", 3200),
        Item("茶杯", 2500, 2),
    ]
    assert total(goods, 200) == 8000


def test_coupon_limit():
    cup = Item("茶杯", 2500)
    assert total([cup], 3000) == 0
'''
CHECKOUT = '''from src.cart import Item, receipt


def checkout():
    """打印本次订单的小票。"""
    basket = [
        Item("乌龙茶", 2800, 2),
        Item("青瓷杯", 3500),
    ]
    for line in receipt(basket, discount=500):
        print(line)


if __name__ == "__main__":
    checkout()
'''
# Record state via the loaded user configuration, never by evaluating editor
# commands from the host. Narrow immutable samples are published by rename.
RECORDER = r"""
set nomore
if empty($TEST_SETUP)
  let g:vimrc_tests = {}
  let g:vimrc_tests[$TEST_ROOT] = {'pytest': [$TEST_PYTHON, '-m', 'pytest', '-q', '--tb=short']}
endif
function! TestObserve(timer) abort
  let menu = get(filter(popup_list(), {_,id -> getwinvar(id, 'vimrc_file_items', 0)}), 0, 0)
  let setup = get(filter(popup_list(), {_,id -> getwinvar(id, 'vimrc_test_setup', 0)}), 0, 0)
  let picker = menu ? menu : setup
  let body = menu ? getbufline(winbufnr(menu),1,'$') : []
  let debug = get(filter(popup_list(), {_,id -> getwinvar(id, 'jvide_debug', 0)}), 0, 0)
  let diff = get(filter(popup_list(), {_, id -> getwinvar(id, '&filetype') ==# 'diff'}), 0, 0)
  let snap = {'connected': get(g:, 'jterm_vim9_connected', 0), 'mode':mode(1),
        \ 'file':expand('%:t'), 'win':win_getid(), 'buf':bufnr(), 'tick':b:changedtick,
        \ 'line':line('.'), 'column':col('.'), 'modified':&modified, 'tabs':&showtabline,
        \ 'windows':winnr('$'), 'task':VimrcTaskSummary(), 'qf':getqflist({'id':0, 'changedtick':0}),
        \ 'native':picker ? getwinvar(picker, 'jterm_native_popup_keys', 0) : 0, 'setup':!!setup,
        \ 'hunks':exists('*simplegit#HunkSnapshot') ? simplegit#HunkSnapshot(bufnr(), 1).total : 0,
        \ 'diff':diff ? getbufline(winbufnr(diff), 1, '$') : [],
        \ 'task_log':&filetype ==# 'vimrctask' ? getline(1) : '',
        \ 'debug':JVideDebugState(), 'card':debug ? getbufline(winbufnr(debug),1,'$') : [],
        \ 'debug_native':debug ? getwinvar(debug, 'jterm_native_popup', 0) : 0,
        \ 'selection':menu ? get(getbufline(winbufnr(menu), line('.', menu)),0,'') : '',
        \ 'preview':filter(copy(body), {_,txt -> stridx(txt,'│') >= 0}),
        \ 'actions':get(body,-1,''), 'error':v:errmsg}
  if !empty($TEST_TERMINAL)
    let g:test_sample = get(g:, 'test_sample', 0) + 1
    let snap.sample = g:test_sample
    let snap.first = line('w0')
    let snap.last = line('w$')
    let snap.row = winline()
    let snap.height = winheight(0)
    let snap.margin = &scrolloff
    let go = get(filter(popup_list(), {_,id -> getwinvar(id, 'vimrc_go', 0)}), 0, 0)
    let snap.go = go ? getbufline(winbufnr(go), 1, '$') : []
    let hosts = get(filter(popup_list(), {_,id -> getwinvar(id, 'jvide_terminals', 0)}), 0, 0)
    let snap.embedded = !empty(filter(popup_list(), {_, id -> getwinvar(id, '&buftype') ==# 'terminal'}))
    let snap.resume = exists('*simpleterminal#HiddenLocal') ? simpleterminal#HiddenLocal() : 0
    let shells = exists('*simpleterminal#HiddenLocals') ? simpleterminal#HiddenLocals() : []
    let snap.shells = map(copy(shells), {_,row -> row.bufnr})
    let snap.aliases = map(shells, {_,row -> row.alias})
    let snap.session_rows = &buftype ==# 'nofile' ? getline(1, 8) : []
    let snap.gutter = [&l:number, &l:relativenumber, &l:signcolumn]
    let snap.focus = get(g:, 'test_focus', 0)
    let snap.hosts = hosts ? get(popup_getoptions(hosts), 'title', '') : ''
    let snap.chosen = hosts ? getbufline(winbufnr(hosts), line('.', hosts))[0] : ''
    if !empty($TEST_CROSS)
      let snap.host_rows = hosts ? getbufline(winbufnr(hosts), 1, '$') : []
      let snap.cwd = getcwd()
      let snap.register = getreg('"')
      let snap.readonly = &readonly
      let snap.path = expand('%:p')
      let snap.contents = sha256(join(getline(1, '$'), "\n"))
    endif
    let snap.screen_column = wincol()
    let snap.terminal = {'program': $TERM_PROGRAM, 'host': VimrcTerminalHost(),
          \ 'title_offer': $JTERM_JVIDE_TUI ==# 'title-v1',
          \ 'follow': exists('*VimrcFollowTerminalTheme') && VimrcFollowTerminalTheme(),
          \ 'inner_shell': has('terminal'),
          \ 'osc': exists('v:termosc') && exists('##TermResponseAll'),
          \ 'host_background': VimrcTerminalBackground(), 'background': &background,
          \ 'title_sync': exists('*VimrcTerminalTitle') && VimrcTerminalTitle(),
          \ 'focus': &esckeys && !empty(&t_fe) && !empty(&t_fd),
          \ 'auto_gui': $JTERM_VIM9_AUTO_GUI, 'ttymouse': &ttymouse, 'pid': getpid(),
          \ 'term': &term, 'env_term': $TERM, 'mouse': &mouse, 'alternate': stridx(&t_ti, "\e[?1049h") >= 0,
          \ 'si': strtrans(&t_SI), 'ei': strtrans(&t_EI), 'sr': strtrans(&t_SR),
          \ 'tui': has('ttyin') && has('ttyout') && !has('gui_running'),
          \ 'bridge': VimrcNativeIde(), 'project': getcwd() ==# $TEST_ROOT}
    let snap.anchor = mode() ==# 'v' ? line('v') : 0
    let snap.text = getline('.')
    if !empty($TEST_TERMINAL_COLORS)
      let colors = get(filter(popup_list(), {_,id -> getwinvar(id, 'jvide_color_picker', 0)}), 0, 0)
      let hover = get(filter(popup_list(), {_,id -> getwinvar(id, 'jvide_color_hover', 0)}), 0, 0)
      let snap.hover = hover ? getbufline(winbufnr(hover), 1, '$') : []
      let snap.colors = colors ? getbufline(winbufnr(colors), 1, '$') : []
      let snap.color_pos = colors ? popup_getpos(colors) : {}
      let snap.color_updates = g:test_color_updates
      let snap.pointer = getmousepos()
      let snap.chip_yank = getreg('a')
      let snap.copied = colors || !empty($TEST_TERMINAL_PICKER_UI) ? getreg('"') : ''
      if !empty($TEST_TERMINAL_PICKER_UI)
        let snap.palette_loaded = bufloaded('src/palette.py')
      endif
    endif
    if !empty($TEST_TERMINAL_SPLITS) || !empty($TEST_TERMINAL_UI)
      let snap.left_releases = get(g:, 'test_left_releases', -1)
    endif
    if (!empty($TEST_TERMINAL_SPLITS) || !empty($TEST_TERMINAL_UI)) && snap.windows == 2
      let snap.enters = get(g:, 'test_entries', 0)
      let snap.panes = []
      for nr in [1, 2]
        let info = getwininfo(win_getid(nr))[0]
        let pos = getcurpos(info.winid)
        call add(snap.panes, {'id':info.winid, 'buf':info.bufnr, 'x':info.wincol, 'y':info.winrow,
              \ 'width':info.width, 'height':info.height, 'gutter':info.textoff,
              \ 'first':info.topline, 'last':info.botline, 'line':pos[1], 'column':pos[2]})
      endfor
    endif
    if !empty($TEST_TERMINAL_UI)
      let snap.path = expand('%:.')
      let snap.pointer = getmousepos()
      let snap.strip = map(range(1, &columns), {_,c -> screenstring(1, c)})
      let footer = map(range(1, &columns), {_,c -> screenstring(&lines - 1, c)})
      let snap.status = join(footer, '')
      let snap.changed = getbufvar('src/cart.py', '&modified')
      let snap.edited = getbufline('src/cart.py', 8)
      let actions = get(filter(popup_list(), {_,id -> getwinvar(id, 'vimrc_actions', 0)}), 0, 0)
      let snap.palette = actions ? getbufline(winbufnr(actions), 1, 16) : []
      let snap.query = actions ? get(popup_getoptions(actions), 'title', '') : ''
      let snap.anchor = mode() ==# 'V' ? line('v') : 0
    endif
    if !empty($TEST_TERMINAL_EXPLORER)
      let snap.clickable = has('statusline_click')
      let snap.go_title = go ? get(popup_getoptions(go), 'title', '') : ''
      let snap.go_pos = go ? popup_getpos(go) : {}
      let snap.cart_listed = buflisted('src/cart.py')
      let closed = get(filter(popup_list(), {_,id -> getwinvar(id, 'vimrc_closed_files', 0)}), 0, 0)
      let snap.recent = closed ? getbufline(winbufnr(closed), 1, '$') : []
      let peek = get(filter(popup_list(), {_,id -> getwinvar(id, 'vimrc_text_preview', 0)}), 0, 0)
      let snap.peek_rows = peek ? getbufline(winbufnr(peek), 1, '$') : []
      let snap.peek_title = peek ? popup_getoptions(peek).title : ''
      let finder = get(filter(popup_list(), {_,id -> index(get(popup_getoptions(id), 'borderhighlight', []), 'SFinderBorder') >= 0}), 0, 0)
      let snap.finder_title = finder ? popup_getoptions(finder).title : ''
      let snap.finder_rows = finder ? getbufline(winbufnr(finder), 1, '$') : []
      let snap.finder_marks = finder ? getmatches(finder) : []
      if !empty($TEST_TERMINAL_PICKER_UI)
        " The enlarged preview is above a still-visible Finder preview.
        let popup = actions ? actions : go ? go : peek ? peek : finder
        let snap.popup_pos = popup ? popup_getpos(popup) : {}
        let snap.header = popup ? map(range(1, &columns), {_,c -> screenstring(snap.popup_pos.line, c)}) : []
        let snap.favorites = get(g:, 'vimrc_action_favorites', [])
        let snap.choice = actions ? get(getbufline(winbufnr(actions), line('.', actions)), 0, '') : ''
        let snap.tabs = [tabpagenr(), tabpagenr('$')]
        let snap.finder_panel = bufname() ==# 'SimpleFinder' ? getline(1, 5) : []
        let snap.recent_at = closed ? line('.', closed) : 0
        let snap.recent_title = closed ? popup_getoptions(closed).title : ''
        let snap.peek_marks = []
        let snap.other_marks = []
        for i in range(1, len(snap.peek_rows))
          for mark in prop_list(i, {'bufnr': winbufnr(peek)})
            if mark.type ==# 'JVidePickerIncSearch'
              call add(snap.peek_marks, strpart(snap.peek_rows[i - 1], mark.col - 1, mark.length))
            elseif mark.type ==# 'JVidePickerSearch'
              call add(snap.other_marks, strpart(snap.peek_rows[i - 1], mark.col - 1, mark.length))
            endif
          endfor
        endfor
      endif
      let snap.history_count = len(g:vimrc_closed_buffers)
      let snap.top = win_screenpos(winnr())[0]
      let snap.bottom = &lines - 1
      let snap.footer = footer
      let snap.tree = []
      for pane in get(snap, 'panes', [])
        if getbufvar(pane.buf, '&filetype') ==# 'simpletree'
          for row in range(pane.y, pane.y + pane.last - pane.first)
            let cells = map(range(pane.x, pane.x + pane.width - 1), {_,c -> screenstring(row, c)})
            call add(snap.tree, {'row': row, 'cells': cells})
          endfor
        endif
      endfor
    endif
  endif
  if !empty($TEST_PEEK)
    let lookup = get(filter(popup_list(), {_,id -> getwinvar(id, 'vimrc_peek', 0)}), 0, 0)
    let snap.lookup = lookup ? getbufline(winbufnr(lookup), 1, '$') : []
    let snap.multi = exists('*simplemulti#Summary') ? simplemulti#Summary() : {}
    let snap.prices = count(join(getline(1, '$'), " "), 'price(')
    let snap.review = &filetype ==# 'vimrcreplace' ? getline(1) : ''
    let snap.cart = getbufline('test_cart.py', 1, '$')
    let snap.orders = getbufline('orders.py', 1, '$')
    let snap.kind = lookup ? getwinvar(lookup, 'jterm_native_popup_kind', '') : ''
    let snap.location = getloclist(0, {'size':0, 'idx':0})
  endif
  if !empty($TEST_CALLS)
    let calls = get(filter(popup_list(), {_,id -> getwinvar(id, 'jvide_calls', 0)}), 0, 0)
    let snap.lookup = calls ? getbufline(winbufnr(calls), 1, '$') : []
    let snap.kind = calls ? getwinvar(calls, 'jterm_native_popup_kind', '') : ''
    let snap.ready = JVideCanCalls()
    let snap.location = getloclist(0, {'size':0, 'idx':0})
  endif
  if !empty($TEST_MOTION)
    let snap.first = line('w0')
    let snap.anchor = mode() ==# 'v' ? line('v') : 0
    let snap.text = getline('.')
    let snap.cc = get(g:, 'simplecc_status', '')
    let snap.pum = pum_getpos()
    let info = complete_info(['selected', 'completed'])
    let snap.selected = info.selected
    let snap.word = get(get(info, 'completed', {}), 'word', '')
    let snap.docs = !empty(filter(popup_list(), {_,id ->
          \ getwinvar(id, 'simplecc_popup_kind', '') ==# 'completion_documentation'}))
  endif
  call writefile([json_encode(snap)], $TEST_STATE . '.tmp')
  call rename($TEST_STATE . '.tmp', $TEST_STATE)
endfunction
if !empty($TEST_TERMINAL_MOTION)
  autocmd WinScrolled * call writefile([json_encode([reltimefloat(reltime()), line('w0'), line('.')])],
        \ $TEST_ROOT . '/scroll.jsonl', 'a')
endif
if !empty($TEST_TERMINAL_SPLITS)
  autocmd WinEnter * let g:test_entries = get(g:, 'test_entries', 0) + 1
  if exists('##KeyInputPre')
    " Observe the resolved key. A mapped release need not set v:event.typed.
    let g:test_left_releases = 0
    autocmd KeyInputPre v let g:test_left_releases += v:char ==# "\<LeftRelease>"
  endif
endif
if !empty($TEST_TERMINAL_UI) && exists('##KeyInputPre')
  let g:test_left_releases = 0
  autocmd KeyInputPre n let g:test_left_releases += v:char ==# "\<LeftRelease>"
endif
if !empty($TEST_TERMINAL_COLORS)
  let g:test_color_updates = 0
  autocmd User JTermVim9PopupChanged let g:test_color_updates += 1
endif
autocmd VimEnter * call timer_start(80, function('g:TestObserve'), {'repeat':-1})
autocmd VimLeavePre * call writefile([], $TEST_STATE . '.exit')
"""


@contextlib.contextmanager
def child(command, env, cwd, log, **options):
    with log.open("w") as handle:
        proc = subprocess.Popen(command, cwd=cwd, env=env, start_new_session=True,
                                stdout=handle, stderr=subprocess.STDOUT, **options)
        try:
            yield proc
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGTERM)
            try:
                proc.wait(timeout=4)
            except subprocess.TimeoutExpired:
                with contextlib.suppress(ProcessLookupError):
                    os.killpg(proc.pid, signal.SIGKILL)
                proc.wait(timeout=4)


def private_workspace(stack, env, binary):
    """Keep the detached host's socket and lease in one private directory."""
    # Long state paths move host.lock to a separate hashed runtime path.
    # Use a short path regardless of --output and stop the host before
    # the temporary directory is removed, including on test failures.
    workspace = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="jvide-ws-", dir="/tmp")))
    env["JTERM_WORKSPACE_STATE_DIR"] = str(workspace)
    stack.callback(stop_lease_owner, workspace / "run/host.lock", workspace, binary)


def stop_lease_owner(lock, workspace, binary):
    with contextlib.suppress(FileNotFoundError, ProcessLookupError):
        pid, started = json.loads(lock.read_text())
        proc = Path("/proc", str(pid))
        with os.fdopen(os.pidfd_open(pid), "rb", buffering=0) as handle:
            # Bind the signal to the live process and verify the private
            # profile, executable, start time and sole command-line flag.
            if ((proc / "stat").read_text().rsplit(") ", 1)[1].split()[19] == str(started)
                    and (proc / "exe").samefile(binary)
                    and (proc / "cmdline").read_bytes().rstrip(b"\0").split(b"\0")[1:] == [b"--jterm-session-host"]
                    and os.fsencode(f"JTERM_WORKSPACE_STATE_DIR={workspace}")
                    in (proc / "environ").read_bytes().split(b"\0")):
                signal.pidfd_send_signal(handle.fileno(), signal.SIGTERM)


def configure_host(out, host, terminal, embedded=False, theme=None):
    if host == "aether":
        # This private display has no shared companion coordinator.
        # In a plain shell, --terminal must override the saved preference
        # for automatic routing without needing the user to turn it off.
        settings = out / "config/aether/workbench.json"
        settings.parent.mkdir(mode=0o700)
        settings.write_text(json.dumps({"vim_workbench": embedded or terminal, "shared_eva": False}))
        settings.chmod(0o600)
    if host == "ember" or (host == "frost" and terminal):
        # Private displays have no desktop companion coordinator to acknowledge
        # a window withdrawal. Keep that service out of this fixture.
        config = out / f"config/{host}/config.toml"
        config.parent.mkdir(mode=0o700)
        config.write_text("eva_companion_enabled = false\nascii_organism_enabled = false\n")
        config.chmod(0o600)
    if theme:
        if host == "aether":
            config = out / "config/aether/appearance.json"
            config.write_text(json.dumps({"theme": theme}))
        else:
            config = out / f"config/{host}/config.toml"
            config.parent.mkdir(mode=0o700, exist_ok=True)
            with config.open("a") as stream:
                if host in ("anvil", "forge"):
                    stream.write('eva_companion_enabled = false\njsh_update_check = "never"\n')
                stream.write(f'theme = "{theme}"\n')
        config.chmod(0o600)


class Window:
    def __init__(self, args, out, env):
        self.host = args.host
        self.check_terminal_ime = args.terminal_ime
        self.terminal = args.terminal
        self.terminal_light = args.terminal_light
        self.terminal_motion = args.terminal_motion
        self.terminal_splits = args.terminal_splits
        self.terminal_colors = args.terminal_colors
        self.terminal_ui = args.terminal_ui
        self.terminal_picker = args.terminal_picker
        self.terminal_explorer = args.terminal_explorer or bool(self.terminal_picker)
        self.terminal_metrics = {}
        self.embedded = args.embedded
        self.shell_launcher = args.shell_launcher
        self.launcher = args.launcher
        self.setup = args.setup
        self.direct_actions = args.direct_actions
        self.debug = args.debug
        self.peek = args.peek
        self.calls = args.calls
        self.motion = args.motion
        self.input_fixtures = args.input_fixtures
        self.source = DEBUG_SOURCE if self.debug else SOURCE
        if self.terminal:
            self.source = self.source.replace('Discounts are calculated from the original price.', '折扣按商品原价计算。')
        if self.terminal_motion:
            env["TEST_TERMINAL_MOTION"] = "1"
        if self.terminal_splits:
            env["TEST_TERMINAL_SPLITS"] = "1"
        if self.terminal_motion or self.terminal_splits:
            # A run of single-height rows provides a stable physical pitch
            # independently of each terminal's fallback CJK font metrics.
            label = "cart item" if self.terminal_splits else "travel across the viewport"
            self.source += "".join(f"# {i:04}  {label} 0123456789\n" for i in range(14, 334))
        if self.calls:
            self.source = (ROOT / "test/fixtures/terminal_calls.py").read_text()
        if self.motion:
            self.source = (ROOT / "test/fixtures/terminal_cart.py").read_text()
        if self.input_fixtures and not self.terminal:
            self.source = "".join("\n" if n == 61 else f"# {n:03} 行 " + "中文 mixed " * 3 + "\n"
                                  for n in range(1, 161))
        self.assertion = 15 if self.debug else 13
        self.out = out
        self.env = env
        self.window = None
        self.choices = None
        self.project = out / "project"
        self.file = self.project / "test_cart.py"
        if self.terminal_colors:
            env["TEST_TERMINAL_COLORS"] = "1"
            self.source = COLOR_SOURCE
            self.file = self.project / "palette.py"
        if self.terminal_ui or self.terminal_explorer:
            env["TEST_TERMINAL_UI"] = "1"
            self.source = UI_SOURCE
            self.file = self.project / "src/cart.py"
            self.file.parent.mkdir()
            (self.project / "tests").mkdir()
            (self.project / "tests/cart.py").write_text(UI_TESTS)
        if self.terminal_explorer:
            env["TEST_TERMINAL_EXPLORER"] = "1"
            (self.project / "src/checkout.py").write_text(CHECKOUT)
            (self.project / "docs").mkdir()
            (self.project / "docs/结算规则.md").write_text("# 结算规则\n\n所有单价均按分计算。\n")
            (self.project / "README.md").write_text("# 茶铺订单\n\n运行 `python -m src.checkout` 查看小票。\n")
        if self.terminal_picker:
            env["TEST_TERMINAL_PICKER_UI"] = "1"
            if self.terminal_picker == "preview_colors":
                env["TEST_TERMINAL_COLORS"] = "1"
                (self.project / "src/palette.py").write_text(COLOR_SOURCE)
            # Keep the target in the middle of a scrollable live buffer.
            teas = ("乌龙茶", "龙井茶", "普洱茶", "茉莉花茶", "红茶")
            self.source += "\n\nCATALOG = [\n"
            for n in range(len(self.source.splitlines()) + 1, 120):
                self.source += f'    Item("{teas[n % len(teas)]} · {n:03}", {n * 50}, {1 + n % 4}),\n'
            self.source += "]\n"
        self.state = out / "vim.json"
        self.file.write_text(self.source)
        if self.peek:
            self.env["TEST_PEEK"] = "1"
            (self.project / "orders.py").write_text(
                "# 订单结算\nfrom cart import price\n\n"
                "def total(items, discount):\n    return sum(price(item, discount) for item in items)\n")
        if self.direct_actions:
            # The temporary index preserves the failed assertion for a diff
            # after the fix, without changing the calling project's Git state.
            for git_args in (["init", "-q"], ["add", "--", self.file.name]):
                subprocess.run(["git", *git_args], cwd=self.project, env=dict(env, GIT_CONFIG_NOSYSTEM="1"),
                               check=True, timeout=8)
        (self.project / "pyproject.toml").touch()
        (out / "home/.vimrc.before").write_text(
            "let g:simplecc_auto_start = 0\nlet g:simplegit_auto_enable = 0\n")
        if self.motion or (self.input_fixtures and not self.terminal):
            self.env["TEST_MOTION"] = "1"
        if self.calls:
            self.env["TEST_CALLS"] = "1"
        if self.motion or self.calls:
            (self.project / "servers.json").write_text(json.dumps({"languageServers": {"pyright": {
                "command": args.pyright, "args": ["--stdio"], "filetypes": ["python"],
                "rootPatterns": ["pyproject.toml"]}}}))
            with (out / "home/.vimrc.before").open("a") as config:
                config.write("let g:simplecc_config_path = $TEST_ROOT .. '/servers.json'\n"
                             "let g:simplecc_auto_install = 0\nlet g:simpletreesitter_auto_install = 0\n")
        # Allow room for a long filename and optional daemon notice before
        # Vim enters Normal mode in the private high-DPI fixture.
        options = "set cmdheight=3\n" if not self.terminal and (self.input_fixtures or self.peek or self.calls) else ""
        (out / "home/.vimrc.local").write_text(options + RECORDER)
        configure_host(out, self.host, self.terminal, self.embedded, "light" if self.terminal_light else None)
        if self.terminal_light:
            self.env["JTERM_JVIDE_BACKGROUND"] = "dark"
            with (out / "home/.vimrc.local").open("a") as vimrc:
                vimrc.write(r"""
autocmd FocusLost * let g:test_focus = -1
autocmd FocusGained * let g:test_focus = 1
command TestDark call echoraw("\e]11;#202326\x07")
command TestReset call echoraw("\e]111\x07")
""")
        self.env.update(TEST_ROOT=str(self.project), TEST_PYTHON=sys.executable, TEST_STATE=str(self.state),
                        TEST_SETUP="1" if self.setup else "")
        self.checks = []

    def xdo(self, *args):
        return subprocess.run(["xdotool", *map(str, args)], env=self.env, capture_output=True,
                              check=args[0] != 'search', text=True, timeout=6).stdout.strip()

    def focus(self):
        self.xdo("windowfocus", "--sync", self.window)

    def window_pid(self):
        return int(self.xdo("getwindowpid", self.window))

    def seed_clipboard(self):
        if shutil.which("xclip", path=self.env["PATH"]):
            subprocess.run(["xclip", "-selection", "clipboard"], env=self.env, input=b"wrong-paste",
                           check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=4)

    def key(self, chord):
        self.xdo("key", "--clearmodifiers", chord)

    def type(self, text):
        self.xdo("type", "--clearmodifiers", "--delay", 35, text)

    def capture(self, name):
        time.sleep(0.75 if self.peek or self.calls or self.terminal or self.host == "aether" else 0.25)
        subprocess.run(["import", "-window", self.window or "root", str(self.out / f"{name}.png")],
                       env=self.env, check=True, timeout=6)

    def observe(self, path=None):
        try:
            return json.loads((path or self.state).read_text())
        except (FileNotFoundError, json.JSONDecodeError):
            return {}

    def wait(self, label, predicate, timeout=None):
        if timeout is None:
            timeout = 60 if (self.peek or self.calls) and self.host == "aether" else 12
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.app.poll() is not None:
                raise RuntimeError(f"Exited with {self.app.returncode} while waiting for {label}")
            state = self.observe()
            if predicate(state):
                self.checks.append(label)
                print(self.host, label, flush=True)
                return state
            time.sleep(0.05)
        raise RuntimeError(f"Timed out waiting for {label}, last state {self.observe()}")

    def mapped(self, _):
        for window in self.xdo("search", "--onlyvisible", "--name", ".").splitlines():
            geometry = self.xdo("getwindowgeometry", "--shell", window)
            size = dict(line.split("=", 1) for line in geometry.splitlines() if "=" in line)
            if int(size.get("WIDTH", 0)) > 500 and int(size.get("HEIGHT", 0)) > 320:
                self.window = window
                return True
        return False

    def aether_choices(self):
        # Wait for WebKit to actually expose a choice before sending Enter.
        # Use the accessibility bus of this private display exclusively.
        address = self.env.get("AT_SPI_BUS_ADDRESS")
        if not address:
            prop = subprocess.check_output(["xprop", "-root", "AT_SPI_BUS"], env=self.env, text=True)
            if '"' not in prop:
                raise RuntimeError("Missing AT-SPI bus on the private display")
            address = prop.split('"')[1]
        os.environ.update(self.env, AT_SPI_BUS_ADDRESS=address)
        import pyatspi
        from gi.repository import GLib

        desktop = pyatspi.Registry.getDesktop(0)
        collection = pyatspi.Collection
        match = collection.MATCH_ALL
        document = None

        def read():
            nonlocal document
            try:
                if document is None:
                    # A development WebKit build can expose the Cargo binary
                    # name to AT-SPI while its frame is already titled Aether.
                    element = next(app for app in desktop
                                   if app and (app.name or "").lower() in ("aether", "tauri-terminal-lab"))
                    for _ in range(16):
                        # WebKit can detach a child between two palette openings.
                        if element is None:
                            return []
                        if element.getRole() in (pyatspi.ROLE_DOCUMENT_WEB, pyatspi.ROLE_DOCUMENT_TEXT):
                            document = element.queryCollection()
                            break
                        element = element[0]
                    else:
                        return []
                rule = document.createMatchRule(pyatspi.StateSet(), match, {}, match, [pyatspi.ROLE_LIST_ITEM],
                                                collection.MATCH_ANY, [], match, False)
                return [row.name or "" for row in document.getMatches(rule, collection.SORT_ORDER_CANONICAL, 18, True)
                        if row is not None]
            except (GLib.Error, IndexError, StopIteration):
                # The WebKit process may still be attaching its document.
                document = None
                return []

        return read

    def palette(self, query):
        self.key("ctrl+shift+p")
        # Losing the leading > while the native picker is opening would
        # turn the command into a filename search.
        time.sleep(1 if self.peek or self.calls else 0.55)
        self.type(query)
        if self.host != "aether":
            time.sleep(0.45)
            return
        if self.choices is None:
            time.sleep(0.8)
            self.choices = self.aether_choices()
        expected = {"!!price": "Peek project text · price", ">peek project": "Peek project text",
                    ">resume peek": "Resume project Peek",
                    ">callers": "Show incoming calls", ">callees": "Show outgoing calls",
                    ">tests last": "Rerun last test selection", ">debug stack": "Show call stack",
                    "[git": "assert price"}.get(query, "test_discount")
        self.wait(f"WebKit shows {query}", lambda _: any(expected in row for row in self.choices()))

    def debug_failure(self, initial, native=False):
        def pause(line, fragment):
            return self.wait(f"debug line {line} with {fragment}", lambda s:
                             s.get("line") == line and s["debug"]["phase"] == "paused"
                             and s["debug_native"] and not s["debug"]["waiting"]
                             and any(fragment in row for row in s["card"])
                             and s["task"]["id"] == 1 and s["qf"] == initial["qf"], 30)

        if not native:
            assert "调试" in self.observe()["actions"]
        self.key("ctrl+b")
        pause(self.assertion, "total = 20")
        self.capture("debug-1-assertion")
        self.key("Return")
        pause(self.assertion, "'count' = 3")
        self.capture("debug-2-expand")
        self.key("h")
        pause(self.assertion, "discount = 5")
        self.key("i")
        pause(5, "discount = 5")
        self.key("j")
        self.key("w")
        pause(5, "★")
        self.key("n")
        stepped = pause(6, "total = 15")
        assert any("★" in row and "total = 15" in row and "← 20" in row for row in stepped["card"])
        self.capture("debug-3-step")
        self.key("d")
        pause(6, "上一步")
        self.capture("debug-3-value")
        self.key("h")
        pause(6, "← 20")
        self.key("Escape")
        self.wait("hide panel without resuming", lambda s: not s.get("card") and s["debug"]["phase"] == "paused")
        self.palette(">debug stack")
        self.capture("debug-4-native")
        self.key("Return")
        pause(6, f"test_cart.py:{self.assertion}")
        self.capture("debug-5-stack")
        self.key("j")
        self.key("Return")
        pause(self.assertion, "cart =")
        self.key("c")
        self.wait("debugged only the failing case", lambda s:
                  s.get("debug", {}).get("phase") == "failed" and s["debug"]["exit"] == 1
                  and s["task"]["id"] == 1 and s["qf"] == initial["qf"] and not s["modified"], 25)
        self.type(" dl")
        self.wait("debug output", lambda s: any("1 failed" in row for row in s["card"]))
        self.capture("debug-6-output")
        self.key("Escape")
        self.wait("return from output", lambda s: not s.get("card") and s.get("line") == self.assertion)

    def screenshot_size(self, name):
        with (self.out / f"{name}.png").open("rb") as image:
            image.seek(16)
            return int.from_bytes(image.read(4), "big"), int.from_bytes(image.read(4), "big")

    def paint_band(self, name, rgb, minimum, *, span=False):
        # Sample the actual window. Font metrics, title bars and pane origins
        # differ between the five hosts. The fixture uses JVide's dark palette.
        image = self.out / f"{name}.png"
        width, _ = self.screenshot_size(name)
        raw = subprocess.check_output(["convert", str(image), "-depth", "8", "rgb:-"],
                                      env=self.env, timeout=8)
        stride = width * 3
        color = bytes.fromhex(rgb)
        rows = [y for y in range(len(raw) // stride)
                if raw.count(color, y * stride, (y + 1) * stride) >= minimum]
        assert rows and rows == list(range(rows[0], rows[-1] + 1)), (name, rgb, rows)
        y = (rows[0] + rows[-1]) // 2
        x = raw.index(color * 5, y * stride, (y + 1) * stride) // 3 % width
        if span:
            end = raw.rindex(color * 5, y * stride, (y + 1) * stride) // 3 % width + 5
            return x, y, end - x
        return x, y, len(rows)

    def drag_selection(self, x, centered_first):
        self.type("21Gzz")
        # 21G may be presented before zz, especially over WebKit IPC.
        self.wait("source after undo", lambda s: s.get("line") == 21 and
                  s["mode"] == "n" and s["first"] == centered_first)
        self.capture("caret")
        _, y, pitch = self.paint_band("caret", "202e40", 240)
        self.xdo("mousemove", "--window", self.window, x, y)
        self.xdo("mousedown", "1")
        try:
            time.sleep(.08)
            for row in range(1, 4):
                self.xdo("mousemove", "--window", self.window, x + 2 * row, y + row * pitch)
                time.sleep(.10)
            self.wait("drag across empty line", lambda s:
                      s.get("anchor") == 21 and s["mode"] == "v" and s["line"] == 24)
        finally:
            self.xdo("mouseup", "1")
        self.capture("drag")
        state = self.observe()
        assert state["anchor"] == 21 and state["line"] == 24 and state["mode"] == "v", state
        self.key("Escape")
        self.wait("leave visual", lambda s: s.get("mode") == "n")
        return {"anchor": state["anchor"], "end": state["line"], "mode": state["mode"]}

    def motion_and_completion(self):
        self.type(":SimpleCCStart")
        self.key("Return")
        self.wait("Pyright ready", lambda s: s.get("cc") in ("ready", "pyright"), 20)
        self.type("21Gzz")
        self.key("asciicircum")
        self.wait("nested block", lambda s: s.get("line") == 21 and s["column"] == 17)
        self.capture("cursor")
        self.key("j")
        self.wait("step", lambda s: s.get("line") == 22)
        self.key("k")
        before = self.wait("step back", lambda s: s.get("line") == 21)
        self.key("ctrl+e")
        moved = self.wait("keyboard scroll", lambda s: s.get("first") == before["first"] + 1)
        self.xdo("mousemove", "--window", self.window, 800, 480)
        self.xdo("click", "5")
        self.wait("wheel after keyboard scroll", lambda s: s.get("first", 0) > moved["first"])
        self.capture("scroll")
        self.type("26Gzz0f.D")
        self.wait("member access", lambda s: s.get("text") == "    return total")
        self.key("a")
        self.key("period")
        initial = self.wait("paged completion", lambda s: s.get("pum", {}).get("scrollbar"), 16)
        count, height = initial["pum"]["size"], initial["pum"]["height"]
        self.capture("menu")
        self.key("Tab")
        first = self.wait("documentation", lambda s: s.get("docs") and s["selected"] >= 0)
        assert first["text"] == initial["text"] and first["column"] == initial["column"]
        self.capture("docs")
        left, y, _ = self.paint_band("docs", "294568", 80)
        _, _, pitch = self.paint_band("docs", "202e40", 240)
        self.xdo("mousemove", "--window", self.window, left + 50, y + 2 * pitch)
        self.xdo("click", "1")
        selected = self.wait("click third candidate", lambda s: s.get("selected") == 2 and s["docs"])
        assert selected["text"] == initial["text"] and selected["column"] == initial["column"]
        self.capture("click")
        self.xdo("click", "5")
        wheeled = self.wait("wheel over completion", lambda s: s.get("selected", -1) > 2 and s["docs"])
        assert wheeled["first"] == initial["first"] and wheeled["text"] == initial["text"]
        target = min(height + 2, count - 1)
        # Observe each real key before requesting the next. This also checks
        # that a later key cannot hide a transient insertion during paging.
        for index in range(wheeled["selected"] + 1, target + 1):
            self.key("Tab")
            step = self.wait(f"Tab selects {index}", lambda s: s.get("selected") == index)
            assert step["text"] == initial["text"] and step["column"] == initial["column"]
        page = self.wait("browse without inserting", lambda s:
                         s.get("selected") == target and s["word"] and s["docs"])
        assert page["text"] == initial["text"] and page["column"] == initial["column"]
        self.capture("page")
        x, y, _ = self.paint_band("page", "294568", 80)
        self.xdo("mousemove", "--window", self.window, x + 50, y)
        self.xdo("click", "--repeat", "2", "--delay", "85", "1")
        self.wait("double click highlighted word", lambda s:
                  s.get("text") == initial["text"] + page["word"] and not s["pum"] and not s["docs"])
        self.capture("accepted")
        final = self.observe()
        assert not final["pum"] and not final["docs"]
        self.key("Escape")
        self.wait("back to normal on the same line", lambda s:
                  s.get("mode") == "n" and s["line"] == initial["line"])
        self.key("u")
        self.wait("undo accepted insertion", lambda s: s.get("text") == "    return total")
        self.key("u")
        self.wait("restore original expression", lambda s:
                  s.get("text") == self.source.splitlines()[25] and not s["modified"])
        drag = self.drag_selection(left + 50, before["first"])
        self.finish(dict(final, candidates=count, menu_rows=height, accepted=page["word"],
                         clicked=selected["word"], wheeled=wheeled["word"], drag=drag))

    def call_hierarchy(self):
        def at(state, line, column):
            return (state.get("line"), state.get("column")) == (line, column) and not state.get("lookup")

        def shows(state, *parts):
            return state.get("kind") == "picker" and all(
                any(part in row for row in state["lookup"]) for part in parts)

        self.type("8G0w")
        self.wait("cursor on gross", lambda s: at(s, 8, 5))
        self.type(":SimpleCCStart")
        self.key("Return")
        origin = self.wait("Pyright call hierarchy", lambda s: s.get("ready"), 60)
        self.palette(">callers")
        self.capture("00-callers")
        self.key("Return")
        self.wait("both callers", lambda s: shows(s, "调用者", "checkout", "compare", "2 处"))
        self.capture("01-incoming")
        self.type("compare")
        self.wait("first call", lambda s: shows(s, "调用点 1/2", "test_cart.py:17:12"))
        self.key("ctrl+j")
        self.wait("second call", lambda s: shows(s, "调用点 2/2", "test_cart.py:17:23"))
        self.capture("02-second-call")
        self.key("ctrl+f")
        self.wait("declaration", lambda s: shows(s, "test_cart.py:16:5")
                  and "声明" in s["lookup"][1] and any("▶" in line and "def compare" in line
                                                       for line in s["lookup"]))
        self.capture("03-declaration")
        self.key("ctrl+f")
        self.key("ctrl+u")
        self.type("checkout")
        self.wait("checkout call", lambda s: shows(s, "调用点 1/1", "test_cart.py:13:16"))
        self.key("Right")
        self.wait("call chain", lambda s: shows(s, "gross / checkout", "test_checkout", "test_cart.py:21:12"))
        self.capture("04-chain")
        self.key("Left")
        self.wait("filtered parent", lambda s: shows(s, "checkout", "test_cart.py:13:16", "1/1")
                  and "checkout" in s["lookup"][1])
        self.key("ctrl+t")
        outgoing = self.wait("outgoing call", lambda s: shows(s, "被调用者", "tax", "test_cart.py:9:20"))
        self.capture("05-outgoing")
        assert all(origin[k] == outgoing[k] for k in (
            "file", "win", "buf", "tick", "line", "column", "windows", "modified", "qf", "location"))
        self.checks.append("Pyright callers, repeated call, declaration, child, filtered parent and callee")
        self.key("Return")
        self.wait("outgoing site jump", lambda s: at(s, 9, 20))
        self.key("ctrl+o")
        self.wait("jump back", lambda s: at(s, 8, 5))
        self.palette(">callees")
        self.key("Return")
        self.wait("native callees", lambda s: shows(s, "被调用者", "tax", "test_cart.py:9:20"))
        self.key("ctrl+l")
        final = self.wait("location list", lambda s: at(s, 8, 5) and s["location"] == {"size": 1, "idx": 1})
        assert final["qf"] == origin["qf"] and not final["modified"] and self.file.read_text() == self.source
        self.checks.append("call-site jump, Vim jump back and location list without quickfix changes")
        self.finish(final)

    def peek_project(self):
        # The fourth match in test_cart.py exists only in the running editor.
        # On a busy WebKit display the Vim bridge may authenticate before
        # keyboard focus reaches the editor. G is idempotent in Normal mode.
        if self.host == "aether":
            for _ in range(4):
                self.type("G")
                time.sleep(1.5)
                if self.observe().get("line") == len(self.source.splitlines()):
                    break
            self.wait("move to last line", lambda s: s.get("line") == len(self.source.splitlines()))
        else:
            self.type("G")
        self.type("oprice(99, 4)")
        self.key("Escape")
        self.type("0")
        origin = self.wait("unsaved call", lambda s: s.get("mode") == "n"
                           and s["modified"] and s["column"] == 1)

        def result(state, count, location):
            return (state.get("kind") == "picker" and state["lookup"] and
                    count in state["lookup"][0] and any("› " + location in row for row in state["lookup"]))

        self.palette(">peek project")
        self.key("Return")
        self.wait("preview word under cursor", lambda s: result(s, "1/6", "orders.py:2:"))
        self.key("Escape")
        self.wait("dismiss preview", lambda s: not s.get("lookup"))
        self.palette("!!price")
        self.capture("00-quick-open")
        self.key("Return")
        self.wait("native project matches", lambda s: result(s, "1/6", "orders.py:2:"))
        self.capture("01-project")
        self.type("test_cart")
        self.wait("filter by filename", lambda s: result(s, "1/4", "test_cart.py:1:"))
        self.key("End")
        last = self.wait("preview unsaved call", lambda s: result(s, "4/4", "test_cart.py:") and
                         any("▶" in row and "price(99, 4)" in row for row in s["lookup"]))
        self.capture("02-unsaved")
        fields = ("win", "buf", "line", "column", "tick", "qf", "location")
        assert all(origin[k] == last[k] for k in fields)
        self.key("ctrl+l")
        exported = self.wait("export filtered locations", lambda s: not s.get("lookup") and
                             s.get("location") == {"size": 4, "idx": 4})
        assert all(origin[k] == exported[k] for k in fields if k != "location")
        self.palette(">resume peek")
        self.key("Return")
        self.wait("resume selected call", lambda s: result(s, "4/4", "test_cart.py:"))
        self.key("ctrl+u")
        self.key("Home")
        self.wait("return to first file", lambda s: result(s, "1/6", "orders.py:2:"))
        self.key("Return")
        self.wait("jump to match", lambda s: s.get("file") == "orders.py" and
                  (s["line"], s["column"]) == (2, 18))
        self.key("ctrl+o")
        self.wait("restore unsaved source", lambda s: s.get("file") == self.file.name and
                  s["modified"] and all(origin[k] == s[k] for k in fields if k != "location"))
        self.type(":JVidePeek price")
        self.key("Return")
        self.wait("reopen all six matches", lambda s: result(s, "1/6", "orders.py:2:"))
        self.type("price(")
        self.key("End")
        self.wait("filter to code", lambda s: result(s, "4/4", "test_cart.py:14:"))
        self.key("ctrl+a")
        picked = self.wait("select only source matches", lambda s: not s.get("lookup") and
                           s.get("multi") == {"count": 3, "primary": 3, "kind": "ranges"})
        assert picked["location"] == exported["location"] and picked["qf"] == origin["qf"]
        self.capture("03-selections")
        # A scaled software WebKit canvas can paint each character before
        # it dispatches the next one. Give the two long Ex commands room
        # to drain without relaxing the deadlines on individual shortcuts.
        command_timeout = 120 if self.host == "aether" else None
        self.type(":SimpleMultiReplace subtotal")
        self.key("Return")
        self.wait("apply three selections", lambda s: s.get("prices") == 0, command_timeout)
        self.key("u")
        restored = self.wait("undo multi-edit", lambda s: s.get("prices") == 3 and s["modified"])
        assert self.file.read_text() == self.source
        assert restored["location"] == exported["location"] and restored["qf"] == origin["qf"]
        # Exclude the unsaved call and transfer exactly the remaining three
        # hits to a two-file review. The native command must restore both
        # the filter and the unchecked row after the original popup closed.
        self.type(":JVidePeek!")
        self.key("Return")
        self.wait("resume code filter", lambda s: result(s, "4/4", "test_cart.py:14:"))
        self.key("ctrl+x")

        def excluded(state):
            return (result(state, "4/4", "test_cart.py:14:") and
                    any("[ ] › test_cart.py:14:" in line for line in state["lookup"]))

        self.wait("exclude unsaved call", excluded)
        self.key("Escape")
        self.wait("retain exclusions", lambda s: not s.get("lookup"))
        self.palette(">resume peek")
        self.key("Return")
        self.wait("native resume with exclusion", excluded)
        self.capture("04-resume")
        self.key("ctrl+e")
        self.type("subtotal")
        self.wait("inline replacement", lambda s: s.get("lookup") and "subtotal" in s["lookup"][0]
                  and any("subtotal(20, 5)" in line for line in s["lookup"]))
        self.capture("05-inline")
        self.key("Return")
        review = self.wait("review selected changes", lambda s: "3/3 处" in s.get("review", "")
                           and "2/2 文件" in s["review"])
        assert review["cart"] == restored["cart"] and review["orders"] == restored["orders"]
        self.capture("06-review")
        self.type("a")
        applied = self.wait("apply across files", lambda s: s.get("file") == self.file.name and
                            s["cart"] == [line.replace("price(", "subtotal(") if "99, 4" not in line else line
                                          for line in restored["cart"]] and
                            s["orders"] == [line.replace("price(", "subtotal(") for line in restored["orders"]])
        assert applied["modified"] and applied["prices"] == 1 and applied["orders"] != restored["orders"]
        assert self.file.read_text() == self.source
        assert (self.project / "orders.py").read_text().splitlines() == restored["orders"]
        self.type(":VimrcReplaceUndo")
        self.key("Return")
        final = self.wait("undo across files", lambda s: s.get("cart") == restored["cart"] and
                          s["orders"] == restored["orders"] and s["modified"], command_timeout)
        assert final["location"] == restored["location"] and final["qf"] == origin["qf"]
        self.finish(final)

    def embedded_shell(self, edited):
        unchanged = ("tick", "win", "text", "line", "column", "modified", "gutter")
        self.type(" vT")
        self.wait("embedded shell action", lambda s: "s 内嵌" in s.get("hosts", ""))
        self.type("s")
        session = self.wait("shell inside Vim", lambda s: s.get("embedded") and s["mode"] == "t")
        self.type("original=$$; pwd > .inside")
        self.key("Return")
        inner = self.project / ".inside"
        self.wait("embedded shell in project", lambda _: inner.exists() and inner.read_text().strip() == str(self.project))
        self.capture("04-embedded")
        self.key("F8")
        state = self.wait("F8 returns to source", lambda s:
                          s.get("mode") == "n" and not s["embedded"] and s["resume"] == session["buf"])
        self.capture("04-resume")
        assert all(state[k] == edited[k] for k in unchanged)
        self.key("F8")
        self.wait("F8 restores terminal input", lambda s:
                  s.get("mode") == "t" and s["embedded"] and s["buf"] == session["buf"])
        self.type("pwd > .restored")
        self.key("Return")
        restored = self.project / ".restored"
        self.wait("resumed shell accepts first command", lambda _:
                  restored.exists() and restored.read_text().strip() == str(self.project))
        self.key("F8")
        back = self.wait("back to unsaved source", lambda s: s.get("mode") == "n" and not s["embedded"])
        assert all(back[k] == edited[k] for k in unchanged)
        self.type(":SimpleTerminalAlias @project")
        self.key("Return")
        self.type(" vTs")
        second = self.wait("independent second shell", lambda s:
                           s.get("mode") == "t" and s["embedded"] and s["buf"] != session["buf"])
        self.type("review=$$; echo $$ > .review")
        self.key("Return")
        review = self.project / ".review"
        self.wait("second shell started", lambda _: review.exists() and review.read_text().strip().isdigit())
        self.key("F8")
        hidden = self.wait("two hidden sessions, newest first", lambda s: s.get("mode") == "n"
                           and s["shells"] == [second["buf"], session["buf"]])
        assert all(hidden[k] == edited[k] for k in unchanged)
        self.type(":SimpleTerminalAlias @review")
        self.key("Return")
        self.wait("both aliases set before opening picker", lambda s:
                  s.get("mode") == "n" and s["aliases"] == ["@review", "@project"])
        self.capture("04-two-shells")
        self.type(" vTh")
        self.wait("session picker shows both aliases", lambda s:
                  all(alias in "\n".join(s.get("session_rows", [])) for alias in ("@review", "@project")))
        self.capture("04-session-picker")
        self.key("ctrl+n")
        self.key("Return")
        self.wait("resume older shell", lambda s: s.get("mode") == "t" and s["buf"] == session["buf"])
        self.type('test "$original" = "$$" && echo $$ > .original')
        self.key("Return")
        original = self.project / ".original"
        self.wait("original shell kept its PID and variables", lambda _: original.exists()
                  and original.read_text().strip().isdigit() and original.read_text() != review.read_text())
        self.type("exit 0")
        self.key("Return")
        self.wait("other session survives first exit", lambda s: s.get("mode") == "n"
                  and s["shells"] == [second["buf"]])
        self.type(":SimpleTerminalLocal @review")
        self.key("Return")
        self.wait("alias locates remaining session", lambda s: "@review" in "\n".join(s.get("session_rows", [])))
        self.key("Return")
        self.wait("resume second shell", lambda s: s.get("mode") == "t" and s["buf"] == second["buf"])
        self.type('test "$review" = "$$" && echo $$ > .same')
        self.key("Return")
        same = self.project / ".same"
        self.wait("second shell kept its PID and variables", lambda _: same.exists() and same.read_text() == review.read_text())
        self.type("exit 0")
        self.key("Return")
        closed = self.wait("clean shell exit returns to source", lambda s:
                           s.get("mode") == "n" and not s["embedded"] and s["resume"] == 0 and not s["shells"])
        assert all(closed[k] == edited[k] for k in unchanged)
        self.checks.append("shell transitions preserve source line numbers and sign column")

    def wait_for_aether_shell(self, pid, cwd=None):
        # The plain /bin/sh ignores startup files (ENV=/dev/null).
        # Only inspect children of this fixture's own WebView host.
        host = str(pid)
        shell = None

        def shell_started(_):
            nonlocal shell
            children = subprocess.run(["ps", "--ppid", host, "-o", "pid="],
                                      text=True, capture_output=True, timeout=4)
            for pid in children.stdout.split():
                with contextlib.suppress(FileNotFoundError, ProcessLookupError):
                    proc = Path("/proc", pid)
                    if ((proc / "cwd").resolve() == (cwd or self.project)
                            and b"-i" in (proc / "cmdline").read_bytes().split(b"\0")):
                        shell = int(pid)
                        return True
            return False

        self.wait("interactive shell started", shell_started, 40)
        return shell

    def close_aether_shell(self, window, shell):
        # Closing while the last PTY is still exiting can trigger the
        # pending-work dialog. Never confirm it on behalf of the user.
        self.key("ctrl+d")
        self.wait("Aether reaped the private shell", lambda _: not Path("/proc", str(shell)).exists(), 25)
        time.sleep(1)  # Let WebKit present the exit notification.
        self.sway(f"[con_id={window}]", "kill")

    def ordinary_shell(self):
        # A mapped window can still be loading its shell. In particular, an
        # early Return cancels startup typing in Aether and clears focus.
        if self.host == "aether":
            self.wait_for_aether_shell(self.window_pid())
            time.sleep(1)
        # Type into the actual shell to check both keyboard focus and cwd.
        ready = self.project / ".shell"
        for _ in range(10):
            if ready.exists() and ready.read_text().strip().isdigit():
                break
            self.type("echo $$ >.shell")
            self.key("Return")
            time.sleep(1.5)
        self.wait("interactive shell in project", lambda _:
                  ready.exists() and ready.read_text().strip().isdigit())
        shell = ready.read_text().strip()

        def open_editor(command, status, previous=None):
            self.type(f"{command}; echo $? $$ >.{status}")
            self.key("Return")
            result = self.project / f".{status}"
            editor = self.wait(command, lambda s: result.exists() or (
                s.get("mode") == "n" and s.get("file") == self.file.name and s["terminal"]["pid"] != previous), 40)
            assert not result.exists(), f"{command} exited before Vim was ready: {result.read_text()}"
            tty = editor["terminal"]
            assert tty["tui"] and tty["project"] and tty["auto_gui"] == "0", tty
            assert not tty["bridge"] and not editor["connected"], editor
            assert tty["host"].lower() == self.host and tty["mouse"] and tty["ttymouse"] == "sgr", tty
            if tty["title_offer"]:
                assert tty["title_sync"] and tty["focus"], tty
                self.checks.append("local host title and focus integration")
            if self.terminal_light:
                assert tty["host_background"] == "light", tty
            if tty["host_background"]:
                assert tty["host_background"] == tty["background"], tty
                self.checks.append("Vim uses local shell background")
            self.checks.append("terminal Vim without native bridge")
            return editor

        def quit_editor(ex, status, code):
            self.type(ex)
            self.key("Return")
            result = self.project / f".{status}"
            self.wait(f"same shell and cwd after {ex}", lambda _: result.exists() and result.read_text().strip(), 20)
            assert result.read_text().split() == [str(code), shell], result.read_text()
            self.checks.append(f"{status} exit status {code}")

        if self.terminal_colors:
            initial = open_editor("jvide palette.py:3:12", "jvide-status")
            self.color_preview(initial)
            quit_editor(":qa!", "jvide-status", 0)
            assert self.file.read_bytes() == self.source.encode()
            (self.out / "result.json").write_text(json.dumps({
                "host": self.host, "display": self.env["GDK_BACKEND"], "checks": self.checks,
                "jvide": {k: v for k, v in initial["terminal"].items() if k != "pid"},
            }, indent=2, ensure_ascii=False))
            return

        if self.terminal_ui or self.terminal_explorer:
            command = ("jvide src/cart.py:4:5" if self.terminal_explorer else
                       "jvide --vsplit src/cart.py:4:5 tests/cart.py:8:5")
            initial = open_editor(command, "jvide-status")
            ui = self.explore_project() if self.terminal_explorer else self.terminal_workspace()
            quit_editor(":qa!", "jvide-status", 0)
            assert self.file.read_bytes() == self.source.encode()
            assert (self.project / "tests/cart.py").read_bytes() == UI_TESTS.encode()
            if self.terminal_explorer:
                assert (self.project / "src/checkout.py").read_bytes() == CHECKOUT.encode()
            if self.terminal_picker == "preview_colors":
                assert (self.project / "src/palette.py").read_bytes() == COLOR_SOURCE.encode()
            self.capture("16-shell" if self.terminal_explorer else "08-shell")
            report_key = self.terminal_picker or ("explorer" if self.terminal_explorer else "ui")
            (self.out / "result.json").write_text(json.dumps({
                "host": self.host, "display": self.env["GDK_BACKEND"], "checks": self.checks,
                "jvide": {k: v for k, v in initial["terminal"].items() if k != "pid"},
                report_key: ui,
            }, indent=2, ensure_ascii=False))
            return

        initial = open_editor("vim test_cart.py", "vim-status")
        assert initial["line"] == 1 and not initial["modified"], initial
        check_title = (self.terminal_light and self.env["GDK_BACKEND"] == "wayland"
                       and initial["terminal"]["title_offer"])
        if check_title:
            self.wait_for_title("JVide · " + self.file.name)
        self.capture("01-terminal")
        if self.terminal_light:
            self.type(" vT")
            self.wait("current host in shell chooser", lambda s:
                      "项目根目录" in s.get("hosts", "") and self.host in s["chosen"].lower()
                      and "当前" in s["chosen"] and "未找到" not in s["chosen"])
            self.capture("01-hosts")
            self.key("Tab")
            self.wait("switch to file directory", lambda s: "文件目录" in s.get("hosts", ""))
            self.key("Escape")
            self.wait("cancel without moving", lambda s: s.get("hosts") == "" and s["line"] == 1
                      and not s["modified"] and s["win"] == initial["win"])
        if self.input_fixtures:
            # Vim's timer can run before the first software-rendered frame.
            try:
                self.paint_band("01-terminal", "343e4c", 240)
            except AssertionError:
                self.capture("01-terminal")
                self.paint_band("01-terminal", "343e4c", 240)
        self.type(" fj")
        self.wait("Space fj quick navigation", lambda s: s.get("go"))
        self.capture("02-quick-open")
        self.type(":4:5")
        preview = self.wait("preview line 4", lambda s:
                            any(line.startswith(">") and "def price" in line for line in s.get("go", [])))
        assert (preview["line"], preview["column"]) == (initial["line"], initial["column"])
        self.capture("03-preview")
        self.key("Return")
        self.wait("jump to 4:5", lambda s: not s.get("go") and (s.get("line"), s.get("column")) == (4, 5))
        self.type("jA  # 中文")
        changed = self.source.splitlines()[4] + "  # 中文"
        self.wait("Chinese edit", lambda s: s.get("mode") == "i" and s["modified"] and s["text"] == changed)
        self.capture("04-edit")
        self.key("Escape")
        edited = self.wait("return to normal", lambda s: s.get("mode") == "n" and s["text"] == changed)
        if self.terminal_light:
            if check_title:
                self.wait_for_title("JVide [+] · " + self.file.name)
            if edited["terminal"]["inner_shell"]:
                self.embedded_shell(edited)
                if check_title:
                    self.wait_for_title("JVide [+] · " + self.file.name)
            if self.env["GDK_BACKEND"] == "wayland" and edited["terminal"]["osc"]:
                self.terminal_palette(edited)
        quit_editor(":wq", "vim-status", 0)
        if check_title:
            self.wait_for_title(None)
        assert self.file.read_text() == self.source.replace(self.source.splitlines()[4], changed)
        final = open_editor("jvide test_cart.py:4:5", "jvide-status", initial["terminal"]["pid"])
        assert (final["line"], final["column"]) == (4, 5) and not final["modified"], final
        self.checks.append("jvide reopened at 4:5")
        self.capture("05-jvide")
        if self.input_fixtures:
            self.terminal_drag()
        if self.terminal_motion:
            self.terminal_flick_and_drag()
        if self.terminal_splits:
            self.terminal_split_input()
        self.type("5G")
        self.wait("saved Chinese text", lambda s: s.get("text") == changed)
        if self.check_terminal_ime:
            self.terminal_ime()
        quit_editor(":cq 7", "jvide-status", 7)
        self.capture("06-shell")
        (self.out / "result.json").write_text(json.dumps({
            "host": self.host, "display": self.env["GDK_BACKEND"], "checks": self.checks,
            "vim": initial["terminal"], "jvide": final["terminal"],
            **self.terminal_metrics}, indent=2, ensure_ascii=False))

    def exercise(self):
        self.wait("mapped window", self.mapped, 30)
        self.focus()
        if self.terminal:
            return self.ordinary_shell()
        if self.embedded:
            # A mapped WebKit window can precede PTY attachment. Require a
            # positive acknowledgement before sending the editor command.
            if self.host == "aether":
                ready = self.project / ".jvide-session-ready"
                for _ in range(4):
                    if ready.exists():
                        break
                    self.type("  mkdir .jvide-session-ready")
                    self.key("Return")
                    deadline = time.monotonic() + 1.5
                    while not ready.exists() and time.monotonic() < deadline:
                        time.sleep(0.05)
                self.wait("interactive shell ready", lambda _: ready.exists(), 2)
            else:
                time.sleep(2)
            self.type("jvide test_cart.py:4:5" if self.shell_launcher else "vim test_cart.py")
            self.key("Return")
        # At high DPI a software-rendered WebKit window may appear well
        # before the initial editor process attaches to the surface.
        initial = self.wait("authenticated editor", lambda s:
                            s.get("connected") and s["file"] == self.file.name and s["mode"] == "n",
                            60 if self.host == "aether" else 30)
        if self.motion:
            # A mapped host can precede PTY attachment. Resize the live editor
            # so the screenshots and Vim agree on the visible menu rows.
            self.xdo("windowsize", "--sync", self.window, 1300, 890)
        origin = {k: initial[k] for k in ("file", "win", "buf", "tick", "line", "column", "qf", "windows")}
        unchanged = lambda s: all(s.get(k) == v for k, v in origin.items())
        assert initial["windows"] == 1 and initial["tabs"] == 1, initial
        if self.shell_launcher or (self.launcher and not self.embedded):
            assert (initial["line"], initial["column"]) == (4, 5), initial
            self.checks.append("launched at exact byte position")
        time.sleep(0.55)
        if self.calls:
            return self.call_hierarchy()
        if self.peek:
            return self.peek_project()
        if self.input_fixtures:
            return self.precision_input()
        if self.motion:
            return self.motion_and_completion()
        self.capture("01-editor")
        self.palette("[test")
        self.key("Down")
        self.capture("02-results")
        self.key("ctrl+Return")
        self.wait("preview on the selected test", lambda s:
                  unchanged(s) and s["native"] and "test_discount" in s["selection"]
                  and any("assert price(" in line for line in s["preview"]))
        self.capture("03-peek")
        self.key("ctrl+g")
        self.key("ctrl+p")
        self.wait("refresh and previous item", lambda s: unchanged(s) and "test_control" in s["selection"])
        self.key("ctrl+n")
        self.wait("next item", lambda s: unchanged(s) and "test_discount" in s["selection"])
        assert not self.observe()["task"].get("id")
        self.key("Escape")
        self.wait("cancel without moving", lambda s: unchanged(s) and not s["preview"])
        self.palette("[test discount")
        self.key("ctrl+Return")
        self.wait("reopen preview", lambda s: unchanged(s) and "test_discount" in s["selection"])
        if self.setup:
            state = self.observe()
            assert "setup" in state["selection"] and "选择测试运行器" in state["actions"], state
            self.key("ctrl+t")
            self.wait("preset selection in Vim", lambda s: unchanged(s) and s["setup"] and s["native"])
            self.capture("03-setup")
            # The explicit pytest preset is the fourth choice. Choosing it
            # cannot run a test or edit a user configuration.
            self.type("4")
            self.key("Return")
            self.wait("configured runner without execution", lambda s:
                      unchanged(s) and "test_discount" in s["selection"] and "setup" not in s["selection"]
                      and "运行" in s["actions"] and not s["task"].get("id"))
        if self.direct_actions:
            self.key("Escape")
            self.wait("close preview before native run", lambda s: unchanged(s) and not s["preview"])
            # Select the second visible row while the Vim cursor stays above
            # both tests. A nearest-test fallback would run test_control.
            self.palette("[test")
            self.key("Down")
            self.key("ctrl+r")
            self.wait("native exact test failed without a popup", lambda s:
                      unchanged(s) and s["task"].get("phase") == "failed"
                      and not s["native"] and not s["preview"] and not s["card"], 25)
            self.palette("[failed discount")
            self.key("ctrl+l")
            self.wait("selected run log", lambda s:
                      s.get("windows") == 2 and "test_discount" in s["task_log"] and s["qf"] == initial["qf"])
            self.capture("04-log")
            self.type("q")
            self.wait("return from selected run log", unchanged)
            self.palette("[failed discount")
        else:
            self.key("ctrl+r")
            self.wait("exact test failed in place", lambda s:
                      unchanged(s) and s["task"].get("phase") == "failed"
                      and "failed" in s["selection"] and "失败位置" in s["actions"]
                      and any("▶" in line and "assert price(" in line for line in s["preview"]), 25)
        self.capture("04-failure")
        if self.debug:
            self.debug_failure(initial, native=self.direct_actions)
        else:
            self.key("ctrl+e")
        self.wait("jump to the assertion", lambda s:
                  s.get("line") == self.assertion and not s["preview"] and s["qf"] == initial["qf"])
        self.capture("05-assertion")
        self.type("$r5")
        self.wait("edit in Vim", lambda s: s.get("line") == self.assertion and s["modified"])
        self.key("ctrl+s")
        self.wait("save through host", lambda s:
                  s.get("line") == self.assertion and not s["modified"]
                  and self.file.read_text() == self.source.replace("16", "15"))
        self.palette(">tests last")
        self.key("Return")
        self.wait("same test passed", lambda s:
                  s.get("task", {}).get("id") == 2 and s["task"]["phase"] == "done", 25)
        self.palette("[done")
        self.capture("06-passed")
        self.key("Return")
        final = self.wait("jump to passed declaration", lambda s:
                          s.get("line") == 12 and s["column"] == 5 and s["qf"] == initial["qf"])
        assert not final["modified"] and final["windows"] == 1
        self.capture("07-return")
        self.type(" vf")
        self.wait("Vim file shortcut", lambda s: s.get("native") and s["line"] == 12)
        self.type("test control")
        self.wait("filter in Vim", lambda s: s.get("native") and "test_control" in s["selection"])
        # Ctrl-V must still open a split with a nonempty clipboard.
        self.seed_clipboard()
        self.key("ctrl+v")
        self.wait("open selected declaration in a split", lambda s:
                  s.get("windows") == 2 and s["win"] != initial["win"] and s["line"] == 8
                  and s["column"] == 5 and not s["preview"] and s["task"]["id"] == 2)
        self.capture("08-split")
        self.type(":close")
        self.key("Return")
        final = self.wait("restore original split", lambda s:
                          s.get("windows") == 1 and s["win"] == initial["win"] and s["line"] == 12
                          and s["column"] == 5 and not s["modified"] and s["qf"] == initial["qf"])
        if self.direct_actions:
            self.type(":SimpleGitEnable")
            self.key("Return")
            self.wait("saved change indexed", lambda s: s.get("hunks") == 1)
            self.palette("[git")
            self.key("ctrl+d")
            self.wait("native diff of repaired assertion", lambda s:
                      s.get("win") == initial["win"] and s["line"] == 12 and s["qf"] == initial["qf"]
                      and any(row.startswith("-") and "== 16" in row for row in s["diff"])
                      and any(row.startswith("+") and "== 15" in row for row in s["diff"]))
            self.capture("09-git")
        self.finish(final)

    def finish(self, final):
        self.type(":qa!")
        self.key("Return")
        exit_marker = Path(str(self.state) + ".exit")
        deadline = time.monotonic() + (20 if (self.peek or self.calls) and self.host == "aether" else 5)
        while not exit_marker.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        assert exit_marker.exists(), "Vim did not acknowledge quit"
        self.checks.append("Vim quit")
        (self.out / "result.json").write_text(json.dumps({
            "host": self.host, "embedded": self.embedded, "shell_launcher": self.shell_launcher,
            "display": self.env["GDK_BACKEND"], "direct_actions": self.direct_actions, "checks": self.checks,
            "final": final}, indent=2, ensure_ascii=False))

    def run(self, binary, terminal_command=None):
        if self.terminal:
            command = [str(terminal_command or binary), "--terminal", "--", str(self.project)]
        elif self.launcher:
            args = ["--workspace", str(self.project)] if self.embedded else [str(self.file) + ":4:5"]
            command = [str(ROOT / "utils/jvide"), "--host", self.host, *args]
        else:
            args = [str(self.project)] if self.embedded else ["--ide", str(self.file)]
            command = [str(binary), *args]
        if "DBUS_SESSION_BUS_ADDRESS" not in self.env:
            command = ["dbus-run-session", "--", *command]
        with child(command, self.env, self.project, self.out / "host.log") as self.app:
            try:
                self.exercise()
                if self.host == "ember" and self.app.poll() is None:
                    self.close_ember(binary)
            except Exception:
                with contextlib.suppress(Exception):
                    self.capture("failure")
                raise

    def close_ember(self, binary):
        # VimLeavePre fires before Vim has released its PTY. Let the
        # frontend reap it before requesting shutdown of its UI loop.
        time.sleep(1.5)
        if self.app.poll() is not None:
            return
        with contextlib.suppress(FileNotFoundError, ProcessLookupError, subprocess.CalledProcessError):
            pid = self.window_pid()
            with os.fdopen(os.pidfd_open(pid), "rb", buffering=0) as handle:
                if Path("/proc", str(pid), "exe").samefile(binary):
                    signal.pidfd_send_signal(handle.fileno(), signal.SIGTERM)
                    assert self.app.wait(timeout=20) == 0, "Ember exited unsuccessfully"


class WaylandWindow(Window):
    def send_pointer(self, event):
        self.pointer.stdin.write(event + "\n")
        self.pointer.stdin.flush()
        if not select.select([self.pointer.stdout], [], [], 4)[0] or self.pointer.stdout.readline() != "done\n":
            raise RuntimeError(f"Wayland pointer failed at {event}")

    def color_preview(self, initial):
        def check(name, present, absent=()):
            self.capture(name)
            raw = subprocess.check_output(["convert", str(self.out / f"{name}.png"),
                                           "-depth", "8", "rgb:-"], env=self.env, timeout=8)
            for rgb in (*present, *absent):
                count = raw.count(bytes.fromhex(rgb) * 3)
                assert (count > 24) == (rgb in present), (name, rgb, count)
            self.checks.append(f"{name} pixels")
            return raw

        assert initial["text"] == "ACCENT = 0x38bdf8" and not initial["modified"]
        check("01-inline", ("38bdf8", "fbbf24", "a78bfa", "ffbb77"))
        self.type("ciw0x37e391")
        self.wait("edit without leaving insert mode", lambda s:
                  s.get("mode") == "i" and s["text"] == "ACCENT = 0x37e391")
        check("02-insert", ("37e391",), ("38bdf8",))
        self.key("Escape")
        self.type("u")
        restored = self.wait("undo live edit", lambda s:
                             s.get("text") == initial["text"] and not s["modified"])
        self.type(" co")
        self.wait("color picker", lambda s: s.get("colors") and "#38bdf8" in s["colors"][1])
        self.type("Ll")
        trial = self.wait("live slider", lambda s: s.get("colors") and "#49bdf8" in s["colors"][1])
        assert trial["tick"] == restored["tick"] and not trial["modified"]
        check("03-picker", ("38bdf8", "49bdf8"))
        # Infer the actual terminal cell size from two known source rows
        # and the original swatch. Coordinates include the host chrome.
        _, first, _ = self.paint_band("01-inline", "38bdf8", 14)
        _, last, _ = self.paint_band("01-inline", "fbbf24", 14)
        pitch = (last - first) / 5
        left, center, span = self.paint_band("03-picker", "38bdf8", 50, span=True)
        cell = span / 25
        width, height = self.screenshot_size("03-picker")
        assert .28 * pitch < cell < .9 * pitch

        def send(action, x, y):
            assert 0 < x < width and 0 < y < height, (action, x, y)
            self.send_pointer(f"{action} {round(x)} {round(y)} {width} {height}")
            # Aether accepts a new press against the presented WebKit
            # frame. Vim can report a new hover or button state before
            # the corresponding frame crosses the software-rendered IPC.
            time.sleep(.85 if self.host == "aether" and action != "down" else .25)

        def pointer(action, column, row=4, picker=trial):
            # A new source anchor can put the picker in another part of
            # the terminal. Its rows are one-based, button offsets zero-based.
            pos = picker["color_pos"]
            dx = pos["core_col"] - trial["color_pos"]["core_col"]
            dy = pos["core_line"] - trial["color_pos"]["core_line"]
            send(action, left + (dx + column + .5) * cell, center + (dy + row - 2) * pitch)

        pointer("move", 17)
        pointer("down", 17)
        try:
            self.wait("press red slider", lambda s: s.get("colors") and s["colors"][1] != trial["colors"][1])
            pointer("move", 53)
            self.wait("drag to maximum", lambda s: s.get("colors") and "#ffbdf8" in s["colors"][1])
        finally:
            pointer("up", 53)
        pixels = check("03-drag", ("ffbdf8", "38bdf8"))
        # Inspect the code itself. The slider can also contain either color.
        band = pixels[int(first - pitch / 2) * width * 3:int(first + pitch / 2) * width * 3]
        assert band.count(bytes.fromhex("ffbdf8") * 3) > 24
        assert self.observe()["tick"] == restored["tick"]
        self.key("Escape")
        self.wait("cancel preserves undo and cursor", lambda s: not s.get("colors") and
                  s["tick"] == restored["tick"] and s["column"] == restored["column"])
        self.type(" coLf")
        self.wait("cycle output format", lambda s: s.get("colors") and s["colors"][10].startswith(">  rgb(72,"))
        self.key("Return")
        self.wait("replace only the literal", lambda s: not s.get("colors") and
                  s["text"] == "ACCENT = rgb(72, 189, 248)")
        check("04-converted", ("48bdf8",), ("38bdf8",))
        self.type("u")
        self.wait("single undo restores literal", lambda s:
                  s.get("text") == initial["text"] and not s["modified"])
        self.type("viw")
        self.wait("visual selection", lambda s: s.get("mode") == "v")
        check("04-visual", ("fbbf24", "a78bfa"), ("38bdf8",))
        self.type('"ay')
        self.wait("yank exact source bytes", lambda s:
                  s.get("mode") == "n" and s["chip_yank"] == "0x38bdf8")
        self.type(" cO")
        check("05-disabled", (), ("38bdf8", "fbbf24", "a78bfa", "ffbb77"))
        self.type(" cO")
        restored_pixels = check("06-restored", ("38bdf8", "fbbf24", "a78bfa", "ffbb77"))

        # The literal follows a quoted CJK label. Use painted cells instead
        # of byte offsets so a byte/column mix-up fails in the actual editor.
        source = self.observe()
        original = '    "待付款": "#fbbf24",'
        # Glyph stems can cover the first or last cell of the center
        # scanline. Sample the complete band to find both drag endpoints.
        triple = bytes.fromhex("fbbf24") * 3
        rows = [restored_pixels[y * width * 3:(y + 1) * width * 3]
                for y in range(round(last - .45 * pitch), round(last + .45 * pitch))]
        x = (min(row.index(triple) for row in rows if triple in row)
             + max(row.rindex(triple) for row in rows if triple in row) + len(triple)) / 6

        # Transparent ARGB, followed by an opaque CSS literal. Verify both
        # the unblended preview and the black/white reference backgrounds.
        send("move", x - 4 * cell, first + 2 * pitch)
        alpha = self.wait("hover ARGB in source", lambda s:
                          s["hover"] and "#94a3b880" in s["hover"][0])
        assert "0x8094a3b8" in alpha["hover"][0] and "ARGB" in alpha["hover"][0]
        check("07-alpha", ("94a3b8", "4a525c", "c9d1db"))
        # The card may lie over the next target. Leave to its left first.
        send("move", x - 14 * cell, first + 2 * pitch)
        self.wait("leave transparent color", lambda s: not s["hover"] and s["pointer"]["line"] == 5)
        send("move", x, last)
        hover = self.wait("hover after wide characters", lambda s:
                          s.get("hover") and "#fbbf24" in s["hover"][0])
        assert not hover["colors"] and hover["pointer"]["line"] == 8
        assert all(hover[k] == source[k] for k in ("column", "line", "win", "buf", "tick", "modified", "mode"))
        # Tinting the underlying literal alone cannot satisfy this check.
        pixels = check("07-hover", ("fbbf24",))
        assert pixels.count(triple) > restored_pixels.count(triple) + 100
        send("move", x, last - pitch)
        self.wait("move off the color", lambda s: not s["hover"] and s["pointer"]["line"] == 7)
        send("move", x, last)
        self.wait("hover again", lambda s: s["hover"] and "#fbbf24" in s["hover"][0])

        def open_chip():
            send("down", x, last)
            send("up", x, last)
            state = self.wait("click color opens picker", lambda s:
                              s["colors"] and "#fbbf24" in s["colors"][1] and not s["hover"])
            assert state["line"] == 8 and state["text"] == original and not state["modified"]
            return state

        def click(state, columns, row=14):
            column = columns[len(columns) // 2]
            before = self.observe()["sample"]
            pointer("move", column, row, state)
            # Let Vim observe the move before injecting the press. On a
            # scaled GTK grid a motion queued during a redraw can otherwise
            # arrive after the button event and change the target row.
            pos = state["color_pos"]
            moved = self.wait(f"picker pointer at {row},{column}", lambda s:
                              s["sample"] >= before + 4 and s["pointer"]["screenrow"] == pos["core_line"] + row - 1
                              and s["pointer"]["screencol"] - pos["core_col"] in columns)
            pointer("down", column, row, state)
            try:
                # Buttons commit on release. Wait for the pressed state to
                # reach Vim even under load on the software compositor.
                self.wait(f"press picker at {row},{column}", lambda s:
                          s["colors"] and s["color_updates"] > moved["color_updates"])
            finally:
                pointer("up", column, row, state)

        opened = open_chip()
        check("08-click", ("fbbf24",))
        click(opened, range(4, 20), 11)
        self.wait("click RGB format", lambda s: s["colors"] and s["colors"][10].startswith(">  rgb(251,"))
        click(opened, range(10))
        copied = self.wait("click copy", lambda s: s["colors"] and "已复制" in s["colors"][12])
        assert copied["copied"] == "rgb(251, 191, 36)" and copied["tick"] == source["tick"]
        check("09-copy", ("fbbf24",))
        click(opened, range(12, 22))
        self.wait("click reset", lambda s: s["colors"] and s["colors"][8].startswith(">  #fbbf24"))
        click(opened, range(30, 31), 5)
        self.wait("click green slider", lambda s: s["colors"] and s["colors"][1] != opened["colors"][1])
        click(opened, range(24, 36))
        self.wait("click cancel preserves source", lambda s: not s["colors"] and s["text"] == original
                  and s["tick"] == source["tick"] and not s["modified"])

        send("move", x, last)
        opened = open_chip()
        # The popup buffer can exist before the scaled grid has finished
        # its first layout. Wait for stable geometry on this second open,
        # which isn't followed by a screenshot like the first one.
        settle = 20 if self.host == "aether" else 5
        opened = self.wait("reopened picker layout", lambda s:
                           s["sample"] >= opened["sample"] + settle and s["colors"] and
                           s["color_pos"] == copied["color_pos"])
        click(opened, range(4, 20), 11)
        self.wait("choose RGB to apply", lambda s: s["colors"] and s["colors"][10].startswith(">  rgb(251,"))
        click(opened, range(38, 52))
        self.wait("click apply keeps surrounding CJK", lambda s: not s["colors"] and s["modified"]
                  and s["text"] == '    "待付款": "rgb(251, 191, 36)",')
        check("10-apply", ("fbbf24",))
        self.type("u")
        self.wait("undo mouse edit", lambda s: s["text"] == original and not s["modified"])

        # A press on a chip must still be a possible Vim selection. Only
        # a release without dragging can become a picker activation.
        send("move", x - 3 * cell, last)
        self.wait("hover before selection", lambda s: s["hover"] and "#fbbf24" in s["hover"][0])
        send("down", x - 3 * cell, last)
        try:
            send("move", x + 3 * cell, last)
            self.wait("drag across color", lambda s: s["mode"] == "v" and s["anchor"] == 8)
        finally:
            send("up", x + 3 * cell, last)
        selection = check("11-drag", ("a78bfa",))
        # A reverse-video hardware cursor can preserve the old foreground
        # at the drag endpoint (Ember at 2x). All six preceding cells must
        # show the selection. Verify the entire span via Vim's yank below.
        for y in range(round(last - .45 * pitch), round(last + .45 * pitch)):
            first_byte = (y * width + round(x - 3.5 * cell)) * 3
            end_byte = (y * width + round(x + 2.4 * cell)) * 3
            assert triple not in selection[first_byte:end_byte], (self.host, y)
        selected = self.observe()
        assert selected["mode"] == "v" and not selected["colors"] and not selected["hover"]
        self.type('"ay')
        self.wait("yank exact dragged color", lambda s:
                  s["mode"] == "n" and s["chip_yank"] == "#fbbf24" and not s["modified"])
        assert not self.observe()["error"], self.observe()

    def explore_project(self):
        source, target = "src/cart.py", "src/checkout.py"
        clicks = []

        def row(cells):
            return "".join(cells).strip()

        def names(s):
            return [row(item["cells"]) for item in s["tree"]]

        def clean(text):
            assert all(c != "\ufffd" and unicodedata.category(c) != "Co" for c in text), text
            return text

        def released(before, after):
            # Some hosts switch buffers on press and process button-up in
            # the next frame. Finish the gesture before sending another.
            return before["left_releases"] < 0 or after["left_releases"] == before["left_releases"] + 1

        first = self.wait("source and directory shortcut", lambda s:
                          s.get("path") == source and s["windows"] == 1 and s["mode"] == "n"
                          and "目录" in row(s["strip"]) and (s["line"], s["column"]) == (4, 5))
        assert first["clickable"], "Vim lacks statusline_click"
        self.capture("01-editor")
        width, height = self.screenshot_size("01-editor")
        # CursorLine spans the single editing window. Sample it again at
        # another line to measure the host's actual pitch, including zoom.
        left, start, span = self.paint_band("01-editor", "343e4c", 240, span=True)
        self.type("20G")
        lower = self.wait("measure editor grid", lambda s: s.get("line") == 20 and s.get("mode") == "n")
        self.capture("explorer-grid")
        _, end, _ = self.paint_band("explorer-grid", "343e4c", 240)
        cell = span / len(first["strip"])
        pitch = (end - start) / (lower["row"] - first["row"])
        top = start - (first["top"] + first["row"] - 2) * pitch
        assert 0 < top < start and .3 * pitch < cell < .85 * pitch, (cell, pitch, top)
        self.type("4G5|")
        editor = self.wait("restore editor cursor", lambda s:
                           s.get("path") == source and (s["line"], s["column"]) == (4, 5))
        if self.host == "aether":
            # Wait for WebKit to present the restored grid before reporting
            # the first click. Vim acknowledges 4G5| ahead of the redraw.
            self.capture("explorer-restored-grid")
            _, painted, _ = self.paint_band("explorer-restored-grid", "343e4c", 240)
            assert abs(painted - start) < pitch / 2, (painted, start)

        def point(col, line):
            x, y = round(left + (col - .5) * cell), round(top + (line - 1) * pitch)
            assert 0 < x < width and 0 < y < height
            return x, y

        def click(s, label, area="strip", double=False, hold=.08):
            if area == "tree":
                entry = next(item for item in s["tree"] if label in row(item["cells"]))
                cells, line, origin = entry["cells"], entry["row"], s["panes"][0]["x"]
            elif area == "preview":
                pos = s["go_pos"]
                n, text = next((i, r) for i, r in enumerate(s["go"], 1) if r.startswith(">") and label in r)
                assert text.isascii() and pos["firstline"] <= n <= pos["lastline"]
                cells, line, origin = list(text), pos["core_line"] + n - pos["firstline"], pos["core_col"]
            elif area == "header":
                cells, line, origin = s["header"], s["popup_pos"]["line"], 1
            elif area == "code":
                pos = s["popup_pos"]
                n, text = next((i, r) for i, r in enumerate(s["peek_rows"], 1) if label in r)
                # Match screenstring() for wide labels in the test fixture.
                cells = [cell for c in text for cell in ((c, "") if unicodedata.east_asian_width(c) in "WF" else (c,))]
                line, origin = pos["core_line"] + n - pos["firstline"], pos["core_col"]
            elif area == "finder":
                pos = s["popup_pos"]
                n, text = next((i, r) for i, r in enumerate(s["finder_rows"], 1) if "· 061" in r)
                assert text.startswith("    Item") and pos["firstline"] <= n <= pos["lastline"]
                cells, line, origin = list(text), pos["core_line"] + n - pos["firstline"], pos["core_col"]
            else:
                cells, line, origin = s[area], s["bottom"] if area == "footer" else 1, 1
            clean(row(cells))
            # Vim represents the second cell of a wide character by "".
            col = next(i for i, c in enumerate(cells) if c and "".join(cells[i:]).startswith(label))
            # Click the × glyph itself, even if the button also includes padding.
            col += origin + len(label) // 2
            x, y = point(col, line)
            clicks.append({"label": label, "area": area, "double": double, "column": col, "row": line,
                           "x": x, "y": y})
            self.send_pointer(f"move {x} {y} {width} {height}")
            time.sleep(.2)
            for _ in range(2 if double else 1):
                self.send_pointer(f"down {x} {y} {width} {height}")
                time.sleep(hold)
                self.send_pointer(f"up {x} {y} {width} {height}")
                time.sleep(.1)

        if self.terminal_picker == "preview_colors":
            result = self.preview_colors_workspace(editor, click, point)
            return dict(result, output_pixels=[width, height], clicks=clicks)
        scenarios = {"preview_search": self.preview_search_workspace,
                     "preview_browse": self.preview_browse_workspace, "preview_jump": self.preview_jump_workspace}
        if self.terminal_picker in scenarios:
            result = scenarios[self.terminal_picker](editor, click)
            return dict(result, output_pixels=[width, height], clicks=clicks)

        if self.terminal_picker == "picker_ui":
            def scroll(pos):
                x, y = point(pos["core_col"] + 4, pos["core_line"] + 3)
                self.send_pointer(f"move {x} {y} {width} {height}")
                time.sleep(.25)
                for _ in range(3):
                    self.send_pointer("wheel 1")
                    time.sleep(.18)

            result = self.picker_workspace(editor, click, scroll)
            return dict(result, output_pixels=[width, height], clicks=clicks)

        click(editor, "目录")
        tree = self.wait("reveal source in project tree", lambda s:
                         s.get("path") == "SimpleTree" and "cart.py" in s["text"]
                         and all(any(name in item for item in names(s))
                                 for name in ("checkout.py", "src/", "tests/", "README.md")))
        sidebar, pane = tree["panes"]
        assert sidebar["id"] == tree["win"] and sidebar["x"] < pane["x"]
        assert pane["id"] == editor["win"] and pane["buf"] == editor["buf"]
        assert (pane["line"], pane["column"]) == (4, 5)
        self.capture("02-explorer")
        self.type("/checkout")
        searching = self.wait("live tree search without opening", lambda s:
                              s.get("win") == sidebar["id"] and "checkout.py" in s["text"]
                              and "查找 1/1" in s["status"] and s["panes"][1] == pane)
        self.capture("02-search")
        self.key("Escape")
        self.wait("cancel restores the original tree view", lambda s:
                  s.get("mode") == "n" and s.get("win") == sidebar["id"]
                  and s["panes"] == tree["panes"] and "查找 1/1" not in s["status"])
        click(tree, "checkout.py", "tree")
        selected = self.wait("single click selects without opening", lambda s:
                             s.get("win") == sidebar["id"] and "checkout.py" in s["text"]
                             and s["panes"][1] == pane and "checkout.py" not in row(s["strip"]))
        self.capture("02-selected")
        self.type("P")
        peek = self.wait("preview checkout without opening a split", lambda s:
                         "checkout.py" in s.get("peek_title", "")
                         and any("def checkout(" in line for line in s["peek_rows"])
                         and s["win"] == sidebar["id"] and s["panes"] == selected["panes"])
        self.capture("02-peek")
        self.key("Escape")
        self.wait("return to the selected tree row", lambda s:
                  not s.get("peek_rows") and s.get("win") == sidebar["id"]
                  and s["panes"] == selected["panes"] and "checkout.py" in s["text"])
        click(selected, "checkout.py", "tree", double=True)
        opened = self.wait("double click opens file in same pane", lambda s:
                           s.get("win") == pane["id"] and s["path"] == target and s["windows"] == 2
                           and "checkout.py" in s["status"] and "cart.py" in row(s["strip"]))
        assert opened["panes"][0]["id"] == sidebar["id"] and opened["buf"] != editor["buf"]
        self.capture("03-open")
        # Stay down past the default CursorHold interval before release.
        click(opened, "checkout.py", "footer", hold=.55)
        revealed = self.wait("status filename focuses matching tree row", lambda s:
                             s.get("win") == sidebar["id"] and "checkout.py" in s["text"]
                             and s["panes"][1] == opened["panes"][1] and "导航" in row(s["strip"]))
        self.capture("04-reveal")
        click(revealed, "导航")
        self.wait("tree navigation targets editor", lambda s:
                  s.get("win") == pane["id"] and s["path"] == target and any("跳到行列" in r for r in s["go"]))
        self.capture("05-navigation")
        self.key("Escape")
        back = self.wait("cancel without moving editor", lambda s:
                         not s.get("go") and s.get("win") == pane["id"] and s["panes"] == opened["panes"])

        def source_view(s):
            return (s.get("win") == pane["id"] and s["path"] == source and s["cart_listed"]
                    and (s["line"], s["column"], s["first"]) == (4, 5, editor["first"]))

        click(back, "cart.py")
        restored = self.wait("buffer bar restores original file and column", lambda s:
                             source_view(s) and s["windows"] == 2 and "目录" in row(s["strip"])
                             and released(back, s))
        click(restored, "目录")
        expanded = self.wait("directory shortcut closes only the tree", lambda s:
                             source_view(s) and s["windows"] == 1 and not s["tree"]
                             and "4:5" in s["status"] and "×" in row(s["strip"]) and released(restored, s))
        # Vim can finish reflowing the editor before the host presents
        # the full-width status line, particularly at double scale.
        self.capture("06-restored")
        click(expanded, "×")
        closed = self.wait("close active file without losing its pane", lambda s:
                           s.get("win") == pane["id"] and s["windows"] == 1 and s["path"] == target
                           and not s["cart_listed"] and "重开" in row(s["strip"]) and released(expanded, s))
        assert closed["buf"] == opened["buf"] and "×" not in row(closed["strip"])
        self.capture("07-closed")
        click(closed, "重开")
        reopened = self.wait("reopen file at its saved column", lambda s:
                             source_view(s) and s["windows"] == 1 and "4:5" in s["status"]
                             and "×" in row(s["strip"]) and "重开" not in row(s["strip"]) and released(closed, s))
        assert not reopened["modified"] and reopened["text"] == editor["text"]
        self.capture("08-reopened")
        click(reopened, "4:5", "footer")
        self.wait("status position previews current line", lambda s:
                  source_view(s) and any(r.startswith(">") and "class Item:" in r for r in s["go"]))
        self.type("13:5")
        self.wait("preview line 13", lambda s:
                  source_view(s) and any(r.startswith(">") and r[1:].strip() == "13" for r in s["go"]))
        for _ in range(3):
            self.key("Left")
        editing = self.wait("place query caret before 3", lambda s:
                            source_view(s) and re.search(r":1[▏|]3:5", s["go_title"]))
        self.capture("09-editing")
        self.key("Delete")
        self.type("4")
        preview = self.wait("edit line 13 to 14 without jumping", lambda s:
                            source_view(s) and re.search(r":14[▏|]:5", s["go_title"])
                            and any(r.startswith(">") and "def total(" in r for r in s["go"]))
        self.capture("10-preview")
        click(preview, "total", "preview")  # middle t of total, byte column 7
        selected = self.wait("pick a source column without moving the editor", lambda s:
                             source_view(s) and re.search(r":14:7[▏|]", s["go_title"]))
        self.key("Return")
        jumped = self.wait("confirm jump in original editor", lambda s:
                           not s.get("go") and s.get("win") == editor["win"] and s["path"] == source
                           and (s["line"], s["column"]) == (14, 7) and s["windows"] == 1)
        self.capture("11-jump")
        self.type(":VimrcGoLine")
        self.key("Return")
        self.wait("open a fresh preview", lambda s: s.get("go") and s["path"] == source)
        self.type("9")
        self.key("ctrl+r")
        recalled = self.wait("recall the confirmed line and byte column", lambda s:
                             re.search(r":14:7[▏|]", s.get("go_title", ""))
                             and (s["line"], s["column"]) == (14, 7))
        self.capture("12-recall")
        self.key("ctrl+y")
        self.wait("recover the unconfirmed draft", lambda s: re.search(r":9[▏|]", s.get("go_title", "")))
        self.key("Escape")
        self.wait("dismiss the draft without jumping", lambda s:
                  not s.get("go") and s["path"] == source and (s["line"], s["column"]) == (14, 7))
        self.type(":badd tests/cart.py")
        self.key("Return")
        same = self.wait("distinguish both cart paths in the bar", lambda s:
                         s.get("path") == source and source in row(s["strip"]) and "tests/cart.py" in row(s["strip"]))
        self.capture("12-names")
        self.type(":buffer src/checkout.py")
        self.key("Return")
        self.wait("switch to checkout before opening the buffer list", lambda s:
                  s.get("path") == target and s["win"] == pane["id"])
        self.type(" bbsrc/cart")
        finder = self.wait("buffer preview follows the saved byte column", lambda s:
                           "src/cart.py 14:7" in s.get("finder_title", "")
                           and any("def total(" in line for line in s["finder_rows"]))
        line = next(i for i, value in enumerate(finder["finder_rows"], 1) if "def total(" in value)
        marks = {mark["group"]: mark.get("pos1") for mark in finder["finder_marks"]}
        assert marks["SFinderPreviewLine"] == [line] and marks["SFinderMatch"] == [line, 7, 1], marks
        self.capture("12-buffers")
        self.key("Return")
        self.wait("return to the previewed buffer and column", lambda s:
                  not s.get("finder_title") and s.get("path") == source and s["win"] == pane["id"]
                  and (s["line"], s["column"]) == (14, 7) and s["windows"] == 1)
        self.type(" bd")
        self.wait("close the source at its new position", lambda s:
                  s.get("history_count") == 1 and not s["cart_listed"] and s["path"] == target)
        self.type(" bd")
        twice = self.wait("two closed files in the bar", lambda s:
                          s.get("history_count") == 2 and "历史 2" in row(s["strip"])
                          and s["path"] == "tests/cart.py" and s["win"] == pane["id"])
        if self.host == "aether":
            # After two rapid buffer switches WebKit can still show the old
            # frame. Aether rejects pointer input until its mouse revision
            # matches the visible grid. Verify the new cursor row first.
            self.capture("explorer-history-grid")
            _, painted, _ = self.paint_band("explorer-history-grid", "343e4c", 240)
            expected = top + (twice["top"] + twice["row"] - 2) * pitch
            assert abs(painted - expected) < pitch / 2, (painted, expected)
        click(twice, "历史")
        recent = self.wait("browse the two saved positions", lambda s:
                           len(s.get("recent", [])) == 2 and target in s["recent"][0]
                           and source in s["recent"][1] and "14:7" in s["recent"][1])
        self.capture("13-history")
        self.type("src/cart")
        self.wait("filter closed files without switching", lambda s:
                  s.get("recent") == recent["recent"][1:] and s["path"] == "tests/cart.py")
        self.capture("14-filter")
        self.key("ctrl+l")
        older = self.wait("preview a closed file without consuming history", lambda s:
                          "14:7" in s.get("peek_title", "") and s["path"] == "tests/cart.py"
                          and any("def total(" in line for line in s["peek_rows"])
                          and not s["cart_listed"] and s["history_count"] == 2)
        self.capture("14-peek")
        self.key("Escape")
        self.wait("restore the closed files filter after preview", lambda s:
                  not s.get("peek_rows") and s.get("recent") == recent["recent"][1:]
                  and s["path"] == "tests/cart.py" and s["history_count"] == 2)
        self.key("Return")
        self.wait("reopen the older file at its exact position", lambda s:
                  not s.get("recent") and s["path"] == source and s["win"] == pane["id"]
                  and (s["line"], s["column"]) == (14, 7) and s["history_count"] == 1
                  and "重开" in row(s["strip"]) and "历史 2" not in row(s["strip"]))
        self.capture("15-return")
        return {"paths": [source, target], "output_pixels": [width, height], "clicks": clicks,
                "tree": [clean(item) for item in names(tree)], "tree_width": sidebar["width"],
                "tabline": clean(row(opened["strip"])), "status": clean(row(opened["footer"])),
                "history": [clean(row(s["strip"])) for s in (expanded, closed, reopened)],
                "queries": [clean(s["go_title"].strip()) for s in (editing, preview, selected, recalled)],
                "tree_search": clean(searching["status"].strip()), "closed_files": recent["recent"],
                "same_names": clean(row(same["strip"])), "buffer_marks": marks,
                "preview_titles": [clean(peek["peek_title"]), clean(finder["finder_title"]), clean(older["peek_title"])],
                "from": f'{reopened["line"]}:{reopened["column"]}',
                "to": [jumped["line"], jumped["column"]], "disk_unchanged": True}

    def show_buffer_preview(self, initial_shot):
        self.type(" bbsrc/cart")
        # The query is rendered while an older result set can still show
        # both src/ files. Wait for the single matching buffer before clicking.
        finder = self.wait("buffer preview shows saved position", lambda s:
                           "src/cart.py" in s.get("finder_title", "") and "60:5" in s["finder_title"]
                           and len(s["finder_panel"]) >= 4 and s["finder_panel"][0].endswith("1 result")
                           and "src/cart" in s["finder_panel"][1]
                           and "src/cart.py" in s["finder_panel"][3] and any("· 061" in r for r in s["finder_rows"]))
        self.capture(initial_shot)
        return finder

    def choose_buffer_location(self, click, initial_shot, selected_shot):
        finder = self.show_buffer_preview(initial_shot)
        # Click the e of Item on line 61. Previewing must not change
        # the underlying editor, query or selected buffer-list row.
        click(finder, "Item", "finder")
        picked = self.wait("select byte 7 in buffer preview", lambda s: "选中 61:7" in "".join(s.get("header", [])))
        marks = self.check_buffer_pick(finder, picked)
        self.capture(selected_shot)
        return finder, picked, marks

    @staticmethod
    def check_buffer_pick(finder, picked, *, transfer=False):
        line = next(i for i, r in enumerate(picked["finder_rows"], 1) if "· 061" in r)
        marks = {mark["group"]: mark.get("pos1") for mark in picked["finder_marks"]}
        assert marks["SFinderPreviewLine"] == [line] and marks["SFinderMatch"] == [line, 7, 1], marks
        expected = finder["finder_panel"].copy()
        if transfer:
            # CTRL-L also updates the chosen position on the result row.
            expected[3] = expected[3].replace("60:5", "选中 61:7")
        assert picked["finder_panel"] == expected, (picked["finder_panel"], expected)
        for key in ("win", "buf", "line", "column", "panes"):
            assert picked[key] == finder[key], (key, picked[key], finder[key])
        return marks

    def preview_colors_workspace(self, editor, click, point):
        target = "src/palette.py"
        pixels = {}

        def swatches(name, state):
            # Read only the displayed popup body. A matching color in the
            # underlying editor or host chrome cannot satisfy this check.
            self.capture(name)
            pos = state["popup_pos"]
            col, line = pos["core_col"], pos["core_line"]
            x, y = point(col, line)
            right, bottom = point(col + pos["core_width"] - 1, line + pos["core_height"] - 1)
            raw = subprocess.check_output(["convert", str(self.out / f"{name}.png"), "-crop",
                                           f"{right-x}x{bottom-y}+{x}+{y}", "-depth", "8", "rgb:-"],
                                          env=self.env, timeout=10)
            # Check solid runs on each literal's row rather than counting
            # text antialiasing or a matching color elsewhere in the popup.
            counts = {}
            rows = state["peek_rows"] or state["finder_rows"]
            stride = (right - x) * 3
            for token, rgb in (("0x38bdf8", "38bdf8"), ("#fbbf24", "fbbf24"),
                               ("rgb(167", "a78bfa"), ("hsl(168", "1abc9c")):
                n = next(i for i, r in enumerate(rows, 1) if token in r)
                assert pos["firstline"] <= n <= pos["lastline"]
                row = line + n - pos["firstline"]
                center = point(col, row)[1] - y
                half = (point(col, row + 1)[1] - y - center) // 2
                band = raw[max(0, center - half) * stride:(center + half) * stride]
                counts[rgb] = band.count(bytes.fromhex(rgb) * 3)
            assert min(counts.values()) > 24, (name, counts, pos)
            pixels[name] = counts
            self.checks.append(f"{name} swatch pixels")

        def preview(label, owner, *parts):
            state = self.wait(label, lambda s: s.get("peek_rows") and all(t in s["peek_title"] for t in parts)
                              and s["peek_title"].strip() in "".join(s["header"]))
            for key in ("win", "buf", "tabs", "qf"):
                assert state[key] == owner[key], (key, state[key], owner[key])
            # [ moves the tree selection. Neither the source editor nor
            # the buffer list should move under a preview.
            first = 1 if owner["path"] == "SimpleTree" else 0
            assert state["panes"][first:] == owner["panes"][first:]
            assert not state["changed"] and not state["error"]
            return state

        click(editor, "目录")
        tree = self.wait("open tree with palette visible", lambda s: s.get("path") == "SimpleTree"
                         and "cart.py" in s["text"] and any("palette.py" in "".join(r["cells"]) for r in s["tree"]))
        self.type("P[")
        palette = preview("show disk palette in tree preview", tree, "palette.py", "1:1", "c 颜色")
        assert not palette["palette_loaded"]
        assert (palette["panes"][1]["line"], palette["panes"][1]["column"]) == (4, 5)
        swatches("02-preview", palette)
        # Chinese labels occupy two screen cells but three UTF-8 bytes.
        click(palette, "#fbbf24", "code")
        picked = preview("click the amber chip after a Chinese label", palette,
                         "8:22", "#fbbf24", "f 格式", "y 复制", "e 调色")
        self.capture("03-chip")
        self.type("c")
        following = preview("visit next RGB literal", palette, "9:19", "rgb(167, 139, 250)")
        self.capture("04-next")
        self.type("C")
        previous = preview("return to start of amber chip", palette, "8:19", "#fbbf24")
        self.capture("05-previous")
        self.type("f")
        formatted = preview("convert chip to 0x without editing", palette, "0xfbbf24")
        self.capture("06-format")
        self.type("y")
        copied = preview("copy converted color", palette, "已复制")
        assert copied["copied"] == "0xfbbf24" and not copied["palette_loaded"]
        assert all(s["peek_rows"] == previous["peek_rows"] for s in (formatted, copied))
        self.capture("07-copy")

        self.type("e")
        picker = self.wait("open original literal in color picker", lambda s:
                           s.get("path") == target and s["colors"] and "#fbbf24" in s["colors"][1])
        assert picker["win"] == editor["win"] and (picker["line"], picker["column"]) == (8, 19)
        assert not picker["peek_rows"] and not picker["modified"]
        self.capture("08-picker")
        self.type("H")
        trial = self.wait("adjust red channel in live preview", lambda s:
                          s.get("colors") and "#ebbf24" in s["colors"][1])
        assert trial["tick"] == picker["tick"] and not trial["modified"]
        self.capture("09-adjust")
        self.key("Escape")
        cancelled = self.wait("cancel color change without editing", lambda s:
                              s.get("path") == target and not s["colors"] and not s["modified"])
        assert cancelled["text"] == COLOR_SOURCE.splitlines()[7] and cancelled["tick"] == picker["tick"]
        self.capture("10-cancel")
        click(cancelled, "目录")
        self.wait("close tree with original chip selected", lambda s: s.get("path") == target
                  and s["windows"] == 1 and (s["line"], s["column"]) == (8, 19))
        self.type(":edit src/cart.py")
        self.key("Return")
        self.wait("switch back to cart before Finder", lambda s: s.get("buf") == editor["buf"])
        self.type(" bbsrc/palette")
        finder = self.wait("preview live palette in Finder", lambda s: target in s.get("finder_title", "")
                           and "8:19" in s["finder_title"] and len(s["finder_panel"]) >= 4
                           and s["finder_panel"][0].endswith("1 result") and "src/palette" in s["finder_panel"][1])
        swatches("11-finder", finder)
        self.key("F4")
        enlarged = preview("enlarge live palette", finder, "8:19", "#fbbf24")
        swatches("12-enlarged", enlarged)
        self.type("c")
        chosen = preview("choose purple RGB in enlarged palette", finder, "9:19", "rgb(167, 139, 250)", "^L 带回")
        self.capture("13-rgb")
        self.key("ctrl+l")
        returned = self.wait("return purple chip to Finder", lambda s:
                             not s.get("peek_rows") and "选中 9:19" in s.get("finder_title", ""))
        expected = finder["finder_panel"].copy()
        expected[3] = expected[3].replace("8:19", "选中 9:19")
        assert returned["finder_panel"] == expected, returned["finder_panel"]
        row = next(i for i, r in enumerate(returned["finder_rows"], 1) if "rgb(167" in r)
        mark = next(m["pos1"] for m in returned["finder_marks"] if m["group"] == "SFinderSwatchPick")
        assert mark == [row, 19, 1], mark
        swatches("14-returned", returned)
        self.key("Return")
        opened = self.wait("open the returned RGB byte", lambda s:
                           s.get("path") == target and (s["line"], s["column"]) == (9, 19))
        assert opened["text"] == COLOR_SOURCE.splitlines()[8] and opened["win"] == editor["win"]
        assert not opened["modified"] and not opened["error"] and not opened["finder_title"]
        self.capture("15-open")
        return {"tree": [s["peek_title"] for s in (palette, picked, following, previous, formatted, copied)],
                "copied": copied["copied"], "picker": [picker["colors"][1], trial["colors"][1]],
                "cancelled": cancelled["text"], "pixels": pixels,
                "buffers": [finder["finder_title"], returned["finder_title"]], "match": mark,
                "enlarged": [s["peek_title"] for s in (enlarged, chosen)],
                "opened": [opened["path"], opened["line"], opened["column"]]}

    def preview_jump_workspace(self, editor, click):
        source, target = "src/cart.py", "src/checkout.py"

        def original(s, line, column):
            return (s.get("path") == source and s["win"] == editor["win"] and s["windows"] == 1
                    and s["tabs"] == [1, 1] and not s["modified"] and (s["line"], s["column"]) == (line, column))

        def preview(label, owner, *parts, after=0, mark=None):
            # Check the cells painted on the terminal as well as the popup's
            # requested title. A hidden preview must not satisfy this wait.
            s = self.wait(label, lambda state:
                          state.get("peek_rows") and state["sample"] > after
                          and (mark is None or state["peek_marks"] == [mark])
                          and all(t in state["peek_title"] for t in parts)
                          and state["peek_title"].strip() in "".join(state["header"]))
            for key in ("win", "buf", "panes", "tabs", "qf", "line", "column"):
                assert s[key] == owner[key], (label, key, s[key], owner[key])
            assert not s["changed"] and not s["error"]
            return s

        click(editor, "目录")
        tree = self.wait("open tree on cart", lambda s: s.get("path") == "SimpleTree" and "cart.py" in s["text"])
        pane = tree["panes"][1]
        assert (pane["id"], pane["line"], pane["column"]) == (editor["win"], 4, 5)
        self.type("P")
        first = preview("tree address button at source cursor", tree, "cart.py", "4:5", ": 定位")
        self.capture("02-preview")
        click(first, ": 定位", "header")
        prompt = preview("start address by clicking the title", tree, ":▏")
        self.type("62:14")
        address = preview("preview byte 14 in Chinese text", tree, ":62:14▏", "Enter 选中")
        assert address["peek_marks"] == ["洱"]
        # Typing an absolute address must not move the field or print
        # the same position a second time before the editable text.
        assert prompt["peek_title"].partition(":▏")[0] == address["peek_title"].partition(":62:14▏")[0]
        assert address["peek_title"].count("62:14") == 1
        self.capture("03-address")
        self.key("Return")
        chosen = preview("confirm address without opening a file", tree, "选中 62:14")
        assert chosen["peek_marks"] == ["洱"] and address["peek_rows"] == chosen["peek_rows"]
        self.capture("04-chosen")
        self.type(":999")
        invalid = preview("report an invalid line", tree, ":999▏", "无效")
        assert not invalid["peek_marks"] and "Enter 选中" not in invalid["peek_title"]
        self.key("Return")
        preview("refuse to jump to a missing line", tree, ":999▏", "无效", after=invalid["sample"])
        self.capture("05-invalid")
        self.key("Escape")
        restored = preview("recover the exact byte after cancelling", tree, "选中 62:14")
        assert restored["peek_rows"] == chosen["peek_rows"] and restored["peek_marks"] == ["洱"]
        self.key("End")
        end = preview("scroll the mark off screen", tree, "zz 回看")
        assert not end["peek_marks"] and any("· 119" in r for r in end["peek_rows"])
        self.capture("06-end")
        self.type("zz")
        centered = preview("recenter Chinese mark", tree, "选中 62:14", mark="洱")
        assert centered["peek_rows"] == chosen["peek_rows"] and centered["peek_marks"] == ["洱"]
        assert "· 062" in centered["peek_rows"][len(centered["peek_rows"]) // 2]
        self.capture("07-centered")
        self.key("ctrl+t")
        tab = self.wait("open a new Vim tab at the selected byte", lambda s:
                        s.get("tabs") == [2, 2] and s.get("path") == source and s["windows"] == 1
                        and not s["peek_rows"] and (s["line"], s["column"]) == (62, 14))
        assert tab["win"] != editor["win"] and tab["buf"] == editor["buf"] and "普洱茶" in tab["text"]
        assert not tab["modified"] and not tab["error"]
        self.capture("08-tab")
        # A late tree refresh must not steal focus after the initial jump.
        settled = self.observe()
        assert settled["sample"] > tab["sample"]
        for key in ("tabs", "win", "buf", "path", "windows", "mode", "line", "column"):
            assert settled[key] == tab[key], (key, tab[key], settled[key])
        self.type(":tabclose")
        self.key("Return")
        back = self.wait("original tab retains tree and editor position", lambda s:
                         s.get("tabs") == [1, 1] and s.get("win") == tree["win"] and s["windows"] == 2)
        assert back["panes"][1] == pane and not back["peek_rows"]
        self.capture("09-original")
        self.type("q")
        self.wait("close tree at original byte", lambda s: original(s, 4, 5))

        self.type("60G5|")
        self.wait("save original buffer position", lambda s: original(s, 60, 5))
        self.type(":edit src/checkout.py")
        self.key("Return")
        self.wait("switch to checkout before Finder", lambda s: s.get("path") == target and s["win"] == editor["win"])
        finder = self.show_buffer_preview("10-finder")
        self.key("F4")
        enlarged = preview("enlarge saved position in Finder", finder, "cart.py", "60:5")
        self.capture("11-enlarged")
        self.type(":61:7")
        location = preview("locate byte 7 in enlarged preview", finder, ":61:7▏", "Enter 选中")
        assert location["peek_marks"] == ["e"]
        self.capture("12-location")
        self.key("Return")
        ready = preview("keep the chosen byte in enlarged preview", finder, "选中 61:7", "^L 带回")
        assert ready["peek_marks"] == ["e"]
        self.capture("13-ready")
        self.key("ctrl+l")
        returned = self.wait("transfer the marked byte to Finder", lambda s:
                             not s.get("peek_rows") and "选中 61:7" in "".join(s.get("header", [])))
        marks = self.check_buffer_pick(finder, returned, transfer=True)
        self.capture("14-returned")
        self.key("Return")
        opened = self.wait("open the transferred byte in the source editor", lambda s:
                           original(s, 61, 7) and not s.get("peek_rows") and not s.get("finder_title"))
        assert opened["buf"] == editor["buf"] and "· 061" in opened["text"] and not opened["error"]
        self.capture("15-open")
        return {"tree": [s["peek_title"] for s in (first, address, chosen, invalid, restored, end, centered)],
                "tab": [tab["path"], tab["line"], tab["column"]], "tabs": [tab["tabs"], back["tabs"]],
                "original": [pane["line"], pane["column"]],
                "buffers": [finder["finder_title"], returned["finder_title"]], "marks": marks,
                "enlarged": [s["peek_title"] for s in (enlarged, location, ready)],
                "opened": [opened["path"], opened["line"], opened["column"]]}

    def preview_browse_workspace(self, editor, click):
        source, target = "src/cart.py", "src/checkout.py"

        def header(s):
            return "".join(s.get("header", []))

        def at(s, path, line, column):
            return (s.get("path") == path and s["win"] == editor["win"] and s["windows"] == 1
                    and (s["line"], s["column"]) == (line, column) and not s["modified"])

        click(editor, "目录")
        tree = self.wait("start on cart with checkout visible", lambda s:
                         s.get("path") == "SimpleTree" and "cart.py" in s["text"]
                         and any("checkout.py" in "".join(r["cells"]) for r in s["tree"]))
        pane = tree["panes"][1]
        assert (pane["id"], pane["line"], pane["column"]) == (editor["win"], 4, 5)

        def preview(label, path, *parts):
            # Match the painted title, not just the requested popup options.
            state = self.wait(label, lambda s:
                              path in s.get("peek_title", "") and all(text in s["peek_title"] for text in parts)
                              and s["peek_rows"] and s["peek_title"].strip() in header(s))
            assert state["win"] == tree["win"] and state["panes"][1] == pane
            assert not state["changed"] and not state["error"] and state["qf"] == editor["qf"]
            return state

        self.type("P")
        first = preview("preview first sibling at live cursor", "cart.py", "1/2", "4:5", "] 下个")
        self.capture("02-preview")
        click(first, "] 下个", "header")
        second = preview("click title to preview second sibling", "checkout.py", "2/2", "1:1")
        assert any("def checkout(" in row for row in second["peek_rows"])
        self.capture("03-neighbor")
        self.type("/item")
        preview("search three Item occurrences", "checkout.py", "/item", "1/3", "1:22")
        self.key("Return")
        preview("confirm search before changing files", "checkout.py", "选中 1:22", "Enter 打开")
        self.type("n")
        chosen = preview("select second occurrence in checkout", "checkout.py", "选中 7:9", "/item", "2/3")
        assert chosen["peek_marks"] == ["Item"] and chosen["other_marks"] == ["Item", "Item"]
        self.capture("04-match")
        self.type("[")
        carried = preview("carry item query to cart", "cart.py", "选中 4:7", "/item", "Enter 打开")
        assert carried["peek_marks"] == ["Item"] and any(r.startswith(">") and "class Item:" in r
                                                       for r in carried["peek_rows"])
        self.capture("05-carry")
        self.type("]")
        restored = preview("restore second occurrence when returning to checkout", "checkout.py",
                           "选中 7:9", "/item", "2/3", "Enter 打开")
        assert restored["peek_rows"] == chosen["peek_rows"] and restored["peek_marks"] == ["Item"]
        self.capture("06-restored")
        self.type("*")
        forward = preview("word search advances to the third Item", "checkout.py", "选中 8:9", "/Item", "3/3")
        assert forward["peek_marks"] == ["Item"] and any(r.startswith(">") and "青瓷杯" in r
                                                       for r in forward["peek_rows"])
        self.capture("07-word")
        self.type("#")
        backward = preview("reverse word search returns to the second Item", "checkout.py", "选中 7:9", "/Item", "2/3")
        self.type("/checkout")
        preview("find a word unique to checkout", "checkout.py", "/checkout", "15:5")
        self.key("Return")
        preview("accept unique term", "checkout.py", "选中 15:5", "/checkout")
        self.type("[")
        empty = preview("report no matches in neighboring cart", "cart.py", "无匹配", ". 原位")
        assert not empty["peek_marks"] and not empty["other_marks"]
        self.capture("08-missing")
        click(empty, ". 原位", "header")
        reset = preview("restore the original position after a miss", "cart.py", "1/2", "4:5", "] 下个")
        assert reset["peek_rows"] == first["peek_rows"] and "无匹配" not in header(reset)
        self.capture("09-reset")
        self.key("Escape")
        back = self.wait("dismiss preview with cart selected in tree", lambda s:
                         s.get("win") == tree["win"] and not s["peek_rows"] and "cart.py" in s["text"])
        assert back["panes"][1] == pane
        self.type("q")
        self.wait("close tree at original source byte", lambda s: at(s, source, 4, 5))

        self.type("60G5|")
        self.wait("save source position before Finder", lambda s: at(s, source, 60, 5))
        self.type(":edit src/checkout.py")
        self.key("Return")
        self.wait("switch to checkout to inspect another buffer", lambda s: at(s, target, 1, 1))
        finder, picked, _ = self.choose_buffer_location(click, "10-finder", "11-picked")
        self.key("F4")
        enlarged = self.wait("enlarge Finder at selected byte", lambda s:
                             "cart.py" in header(s) and "61:7" in header(s) and s.get("peek_marks") == ["e"])
        self.capture("12-enlarged")
        self.type("/item")
        self.wait("find Item covering selected byte", lambda s:
                  "/item" in header(s) and "61:5" in header(s) and s.get("peek_marks") == ["Item"])
        self.key("Return")
        self.wait("keep enlarged preview after confirming query", lambda s: "选中 61:5" in header(s))
        self.type("n")
        found = self.wait("next Item in enlarged view", lambda s:
                          "选中 62:5" in header(s) and any(r.startswith(">") and "· 062" in r for r in s["peek_rows"]))
        self.capture("13-large-search")
        self.key("Escape")
        cancelled = self.wait("cancel enlarged view to restore Finder selection", lambda s:
                              not s.get("peek_rows") and "选中 61:7" in header(s))
        for step in (enlarged, found, cancelled):
            for key in ("finder_panel", "finder_rows", "finder_title", "win", "buf", "line", "column", "panes"):
                assert step[key] == picked[key], (key, step[key], picked[key])
        self.capture("14-cancel")
        self.key("F4")
        self.wait("reopen Finder preview at the original pick", lambda s:
                  "cart.py" in header(s) and "61:7" in header(s) and s.get("peek_marks") == ["e"])
        self.key("Return")
        opened = self.wait("open enlarged location in original editor", lambda s:
                           at(s, source, 61, 7) and not s.get("peek_rows") and not s.get("finder_title"))
        assert not opened["error"] and opened["qf"] == editor["qf"] and opened["history_count"] == 0
        self.capture("15-open")
        return {"tree": [s["peek_title"] for s in (first, second, chosen, carried, restored)],
                "word": [forward["peek_title"], backward["peek_title"]],
                "miss": [empty["peek_title"], reset["peek_title"]],
                "buffers": [finder["finder_title"], picked["finder_title"], cancelled["finder_title"]],
                "enlarged": [enlarged["peek_title"], found["peek_title"]],
                "opened": [opened["path"], opened["line"], opened["column"]]}

    def preview_search_workspace(self, editor, click):
        source, target = "src/cart.py", "src/checkout.py"

        def at(s, path, line, column):
            return (s.get("path") == path and s["win"] == editor["win"]
                    and (s["line"], s["column"]) == (line, column) and not s["modified"])

        def header(s):
            return "".join(s.get("header", []))

        # Leave an exact position for the next buffer-list preview.
        self.type("60G5|")
        self.wait("place source at first Item on line 60", lambda s: at(s, source, 60, 5))
        self.type(" e")
        tree = self.wait("reveal checkout in the tree", lambda s:
                         s.get("path") == "SimpleTree" and any("checkout.py" in "".join(r["cells"]) for r in s["tree"]))
        self.capture("02-tree")
        click(tree, "checkout.py", "tree")
        selected = self.wait("select checkout in tree", lambda s:
                             s.get("win") == tree["win"] and "checkout.py" in s["text"])
        self.type("P")
        preview = self.wait("read checkout source without opening", lambda s:
                            "checkout.py" in header(s) and any("def checkout(" in r for r in s["peek_rows"]))
        self.capture("03-preview")
        self.type("/item")
        search = self.wait("lowercase query highlights Item at first match", lambda s:
                           "/item" in header(s) and "1/3" in header(s) and "1:22" in header(s)
                           and s["peek_marks"] == ["Item"] and s["other_marks"] == ["Item", "Item"])
        self.capture("04-search")
        self.key("Return")
        confirmed = self.wait("accept query without opening the file", lambda s:
                              "选中 1:22" in header(s) and "Enter 打开" in header(s))
        self.type("n")
        match = self.wait("next occurrence selects the first basket entry", lambda s:
                          "选中 7:9" in header(s) and any(r.startswith(">") and "乌龙茶" in r for r in s["peek_rows"]))
        self.capture("05-next")
        self.type("/")
        self.key("ctrl+u")
        self.type("missing")
        empty = self.wait("show no match for an unknown word", lambda s:
                          "missing" in header(s) and "无匹配" in header(s)
                          and not s["peek_marks"] and not s["other_marks"])
        self.capture("06-missing")
        self.key("Escape")
        restored = self.wait("escape restores accepted location", lambda s:
                             s.get("peek_title") == match["peek_title"] and s["peek_rows"] == match["peek_rows"]
                             and "Enter 打开" in header(s))
        for step in (preview, search, confirmed, match, empty, restored):
            assert step["win"] == selected["win"] and step["panes"] == selected["panes"]
            assert not step["error"] and not step["changed"] and step["qf"] == editor["qf"]
        self.capture("07-restored")
        click(restored, "Enter", "header")
        opened = self.wait("title opens accepted search match in original editor", lambda s:
                           not s.get("peek_rows") and at(s, target, 7, 9) and s["windows"] == 2)
        self.capture("08-open")

        click(opened, "目录")
        self.wait("close tree without changing the opened position", lambda s:
                  at(s, target, 7, 9) and not s["tree"] and s["windows"] == 1)
        finder, picked, marks = self.choose_buffer_location(click, "09-finder", "10-picked")
        self.key("Return")
        self.wait("open the chosen byte in cart", lambda s:
                  at(s, source, 61, 7) and s["windows"] == 1 and not s["finder_title"])
        self.capture("11-cart")

        self.type(":badd tests/cart.py")
        self.key("Return")
        self.wait("register the third file", lambda s: at(s, source, 61, 7) and "tests/cart.py" in "".join(s["strip"]))
        self.type(" bd")
        self.wait("close cart at the chosen position", lambda s: s.get("history_count") == 1 and at(s, target, 7, 9))
        self.type(" bd")
        closed = self.wait("keep two files in history", lambda s:
                           s.get("history_count") == 2 and s["path"] == "tests/cart.py")
        self.type(" bhsrc/")
        recent = self.wait("filter closed files without reopening", lambda s:
                           "src/" in s.get("recent_title", "") and len(s["recent"]) == 2
                           and target in s["recent"][0] and source in s["recent"][1])
        self.key("ctrl+l")
        newer = self.wait("preview the most recent search match", lambda s:
                          "1/2" in header(s) and "7:9" in header(s) and s["recent_at"] == 1
                          and any(r.startswith(">") and "乌龙茶" in r for r in s["peek_rows"]))
        self.capture("12-recent")
        self.type("]")
        older = self.wait("cycle to older preview while retaining the filter", lambda s:
                          "2/2" in header(s) and "61:7" in header(s) and s["recent_at"] == 2
                          and any(r.startswith(">") and "· 061" in r for r in s["peek_rows"]))
        self.capture("13-older")
        self.key("Escape")
        back = self.wait("return to filtered history on the older file", lambda s:
                         not s.get("peek_rows") and s.get("recent_at") == 2 and "src/" in s["recent_title"])
        for step in (newer, older, back):
            assert step["recent"] == recent["recent"] and step["history_count"] == 2
            assert all(step[k] == closed[k] for k in ("win", "buf", "line", "column", "tick", "modified"))
        self.capture("14-history")
        self.key("Return")
        returned = self.wait("reopen just the older file at its chosen byte", lambda s:
                             not s.get("recent") and at(s, source, 61, 7) and s["history_count"] == 1)
        assert returned["windows"] == 1 and not returned["error"] and returned["qf"] == editor["qf"]
        self.capture("15-return")
        return {"search": [s["peek_title"] for s in (search, confirmed, match, empty, restored)],
                "marks": {"active": search["peek_marks"], "other": search["other_marks"]},
                "opened": [opened["path"], opened["line"], opened["column"]],
                "buffers": [finder["finder_title"], picked["finder_title"]], "buffer_marks": marks,
                "history": [newer["peek_title"], older["peek_title"]], "filter": back["recent_title"],
                "returned": [returned["path"], returned["line"], returned["column"]],
                "remaining": returned["history_count"]}

    def picker_workspace(self, editor, click, scroll):
        def header(s):
            return "".join(s.get("header", []))

        def source(s):
            return all(s.get(k) == editor[k] for k in ("win", "buf", "line", "column", "tick", "modified"))

        self.type(" vAfinder")
        actions = self.wait("action title offers favorite and clear", lambda s:
                            "^F 收藏" in header(s) and "^U 清空" in header(s) and "finder" in header(s))
        assert source(actions) and actions["choice"] and not actions["favorites"]
        self.capture("02-actions")
        click(actions, "^F 收藏", "header")
        saved = self.wait("favorite keeps the selected action", lambda s:
                          "^F 取消收藏" in header(s) and len(s["favorites"]) == 1)
        assert source(saved) and saved["choice"].startswith("+") and saved["choice"][1:] == actions["choice"][1:]
        self.capture("03-favorite")
        click(saved, "取消收藏", "header")
        removed = self.wait("unfavorite without executing", lambda s:
                            "^F 收藏" in header(s) and not s["favorites"] and s["choice"] == actions["choice"])
        click(removed, "^U 清空", "header")
        cleared = self.wait("clear query restores actions", lambda s:
                            s.get("palette") and "finder" not in header(s) and "^U 清空" not in header(s))
        assert source(cleared) and cleared["palette"] != actions["palette"]
        self.capture("04-cleared")
        self.key("Escape")
        self.wait("dismiss actions in source", lambda s: source(s) and not s.get("palette"))

        self.type(" fj:60:5")
        address = self.wait("line title offers jump", lambda s:
                            ":60:5" in header(s) and "Enter 跳转" in header(s) and s.get("go"))
        assert source(address) and any(r.startswith(">") and "060" in r for r in address["go"])
        self.capture("05-location")
        click(address, "Enter 跳转", "header")

        def at_target(s):
            return (s.get("path") == "src/cart.py" and s["win"] == editor["win"] and s["windows"] == 1
                    and (s["line"], s["column"]) == (60, 5) and not s["modified"] and not s.get("go"))

        self.wait("title jump to exact byte", at_target)
        self.capture("06-jump")
        self.type(":edit README.md")
        self.key("Return")
        self.wait("switch away from saved location", lambda s: s.get("path") == "README.md")
        self.type(" bbsrc/cart")
        finder = self.wait("preview saved buffer position and visible range", lambda s:
                           "src/cart.py" in s.get("finder_title", "") and "60:5" in s["finder_title"]
                           and "/120" in s["finder_title"] and len(s["finder_panel"]) >= 4
                           and "src/cart" in s["finder_panel"][1] and "src/cart.py" in s["finder_panel"][3])
        assert any("060" in text for text in finder["finder_rows"])
        self.capture("07-buffer")
        scroll(finder["popup_pos"])
        self.wait("wheel moves buffer preview", lambda s:
                  s.get("finder_rows") and s["finder_rows"][0] != finder["finder_rows"][0])
        self.capture("08-scrolled")
        shifted = self.observe()
        assert shifted["finder_rows"][0] in finder["finder_rows"][1:]
        assert "60:5" in shifted["finder_title"] and shifted["finder_title"] != finder["finder_title"]
        for key in ("finder_panel", "win", "buf", "line", "column", "panes"):
            assert shifted[key] == finder[key], (key, shifted[key], finder[key])
        click(shifted, "60:5", "header")
        reset = self.wait("preview title recenters the saved target", lambda s:
                          s.get("finder_title") == finder["finder_title"] and s["finder_rows"] == finder["finder_rows"])
        assert reset["finder_panel"] == finder["finder_panel"] and reset["panes"] == finder["panes"]
        self.capture("09-recenter")
        self.key("Return")
        self.wait("open original buffer at saved byte", at_target)

        self.type(" e")
        tree = self.wait("reveal checkout in the tree", lambda s:
                         s.get("path") == "SimpleTree" and any("checkout.py" in "".join(r["cells"]) for r in s["tree"]))
        self.capture("10-tree")
        click(tree, "checkout.py", "tree")
        selected = self.wait("select checkout in tree", lambda s: s.get("win") == tree["win"] and "checkout.py" in s["text"])
        self.type("P")
        peek = self.wait("read checkout source without opening", lambda s:
                         "checkout.py" in s.get("peek_title", "") and any("def checkout(" in r for r in s["peek_rows"]))
        assert peek["panes"] == selected["panes"]
        self.capture("11-read")
        # Select the middle character of checkout in "def checkout():".
        click(peek, "checkout", "code")
        picked = self.wait("choose byte in preview without changing either pane", lambda s:
                           "选中 4:9" in header(s) and "Enter" in header(s)
                           and any(r.startswith(">") and "def checkout(" in r for r in s["peek_rows"]))
        assert picked["win"] == selected["win"] and picked["panes"] == selected["panes"]
        self.capture("12-selected")
        click(picked, "Enter", "header")
        opened = self.wait("title opens chosen preview byte in original editor", lambda s:
                           not s.get("peek_rows") and s.get("path") == "src/checkout.py" and s["win"] == editor["win"]
                           and (s["line"], s["column"]) == (4, 9) and s["windows"] == 2)
        assert not opened["modified"] and not opened["error"] and opened["qf"] == editor["qf"]
        self.capture("13-open")
        return {"actions": [s["query"] for s in (actions, saved, cleared)], "jump": [60, 5],
                "buffers": [s["finder_title"] for s in (finder, shifted, reset)],
                "tree": [peek["peek_title"], picked["peek_title"]], "opened": [opened["path"], 4, 9]}

    def terminal_workspace(self):
        paths = ("src/cart.py", "tests/cart.py")

        def strip(state):
            return "".join(state.get("strip", []))

        def screen(state):
            tabline, status = strip(state).strip(), state["status"].strip()
            assert all(c != "\ufffd" and unicodedata.category(c) != "Co"
                       for c in tabline + status), (tabline, status)
            return {"tabline": tabline, "status": status}

        first = self.wait("same-name files in two panes", lambda s:
                          s.get("path") == paths[0] and s.get("panes") and s["mode"] == "n"
                          and all(name in strip(s) for name in (*paths, "导航 Space fj", "动作 Space vA")))
        left, right = first["panes"]
        assert left["buf"] != right["buf"] and left["id"] == first["win"]
        assert [(p["line"], p["column"]) for p in (left, right)] == [(4, 5), (8, 5)]
        self.capture("01-split")
        width, height = self.screenshot_size("01-split")
        self.type(":wincmd w")
        self.key("Return")
        peer = self.wait("keyboard focus on tests", lambda s:
                         s.get("win") == right["id"] and s["path"] == paths[1] and s["panes"] == first["panes"])
        self.capture("ui-grid")
        # Measure the two active-line bands in output pixels. No assumed
        # sidebar, decoration, cell dimensions or device scale enter a click.
        x1, y1, _ = self.paint_band("01-split", "343e4c", 160)
        x2, y2, _ = self.paint_band("ui-grid", "343e4c", 160)
        cell = (x2 - x1) / (right["x"] - left["x"])
        pitch = (y2 - y1) / (peer["row"] - first["row"])
        y = round(y1 - (left["y"] + first["row"] - 2) * pitch)
        assert .30 * pitch < cell < .85 * pitch and 0 < y < y1, (cell, pitch, y)
        clicks = []

        def click(state, label):
            # A wide character occupies two Vim cells, the second of which
            # screenstring() reports as empty. Keep these when locating text.
            cells = state["strip"]
            start = next(i for i in range(len(cells)) if "".join(cells[i:]).startswith(label) and cells[i])
            column = start + (len(label) // 2 if label.isascii() else 1)
            x = round(x1 + (column + .5) * cell)
            assert 0 < x < width
            clicks.append({"label": label, "column": column + 1, "x": x, "y": y})
            for action, delay in [("move", .2), ("down", .12), ("up", 0)]:
                self.send_pointer(f"{action} {x} {y} {width} {height}")
                time.sleep(delay)

        # A tab switches on button-down. Wait for Vim to receive button-up
        # before the next gesture, even when the compositor is under load.
        def released(state):
            return state["left_releases"] < 0 or state["left_releases"] == len(clicks)

        click(peer, paths[0])
        self.wait("buffer click reuses source pane", lambda s:
                  s.get("win") == left["id"] and s["path"] == paths[0] and s["panes"] == first["panes"]
                  and released(s))
        self.type("8GA  # 默认数量")
        changed = self.source.splitlines()[7] + "  # 默认数量"
        inserted = self.wait("unsaved Chinese change in buffer bar", lambda s:
                             s.get("mode") == "i" and s["changed"] and s["edited"] == [changed]
                             and "src/cart.py +" in strip(s))
        self.capture("02-modified")
        self.key("Escape")
        dirty = self.wait("normal mode with unsaved change", lambda s:
                          s.get("mode") == "n" and s["modified"] and s["text"] == changed)
        click(dirty, paths[1])
        switched = self.wait("switch without saving or duplicating", lambda s:
                             s.get("win") == right["id"] and s["path"] == paths[1]
                             and not s["modified"] and s["changed"] and s["panes"] == dirty["panes"]
                             and "src/cart.py +" in strip(s) and released(s))
        self.capture("03-switch")
        click(switched, paths[0])
        restored = self.wait("return to original edit and cursor", lambda s:
                             s.get("win") == left["id"] and s["panes"] == dirty["panes"]
                             and s["modified"] and s["text"] == changed and s["tick"] == dirty["tick"]
                             and released(s))
        assert self.file.read_bytes() == self.source.encode()
        click(restored, "导航")
        self.wait("click navigation on buffer bar", lambda s: s.get("go"))
        self.capture("04-quick-open")
        self.type(":14:5")
        preview = self.wait("preview total without moving", lambda s:
                            any("def total(" in row for row in s.get("go", [])))
        assert preview["panes"] == dirty["panes"]
        self.capture("05-preview")
        self.key("Return")
        target = self.wait("confirm line 14 column 5", lambda s:
                           not s.get("go") and (s.get("line"), s.get("column")) == (14, 5))
        self.type(" vA")
        self.wait("Space vA opens actions", lambda s: s.get("palette"))
        self.type("find")
        actions = self.wait("filter file actions", lambda s:
                            "find" in s.get("query", "") and any("SimpleFinderFiles" in row for row in s["palette"]))
        self.capture("06-actions")
        self.key("Escape")
        self.wait("dismiss actions without executing", lambda s: not s.get("palette") and s.get("panes") == target["panes"])
        self.type("V5j")
        visual = self.wait("select total by line", lambda s:
                           s.get("mode") == "V" and s["anchor"] == 14 and s["line"] == 19
                           and "V-LINE" in s["status"] and "6 lines" in s["status"])
        assert visual["panes"][1] == right and visual["changed"] and visual["edited"] == [changed]
        self.capture("07-selection")
        self.key("Escape")
        self.wait("leave line selection", lambda s: s.get("mode") == "n" and s["modified"])
        return {"paths": paths, "output_pixels": [width, height], "clicks": clicks,
                "initial": screen(first), "insert": screen(inserted), "switched": screen(switched),
                "visual": screen(visual), "edit_cursor": [dirty["line"], dirty["column"]],
                "preview_target": [target["line"], target["column"]], "actions": actions["palette"][:5],
                "selection": [visual["anchor"], visual["line"]], "disk_unchanged": True}

    def wait_for_title(self, expected):
        # Verify the title exposed to the desktop, independently of Vim's
        # own title settings. A restored shell may include the working path.
        def matches(node):
            if node.get("id") == self.window:
                title = node.get("name") or ""
                return bool(title) and (expected in title if expected else "JVide" not in title)
            return any(matches(child) for child in node.get("nodes", []) + node.get("floating_nodes", []))

        self.wait("desktop title " + (expected or "returns to shell"),
                  lambda _: matches(self.sway("-t", "get_tree")), 25)

    def terminal_palette(self, edited):
        # Change the real pane color, then switch away and back through
        # the compositor. Both focus events and OSC replies cross the PTY.
        assert edited["terminal"]["follow"], edited["terminal"]

        def sibling(node):
            if node.get("pid") and node.get("visible") and node.get("app_id") and node["id"] != self.window:
                return node["id"], node["pid"]
            for child_node in node.get("nodes", []) + node.get("floating_nodes", []):
                if found := sibling(child_node):
                    return found
            return None

        other = None
        for command, expected in (("TestDark", "dark"), ("TestReset", "light")):
            self.type(":" + command)
            self.key("Return")
            self.wait(command, lambda s: s.get("mode") == "n" and s["sample"] > edited["sample"])
            if other is None:
                # Keep both windows mapped. An occluded renderer may receive
                # no frame callback until the user returns to its workspace.
                self.type(" vt")
                self.wait("open project shell window", lambda _: sibling(self.sway("-t", "get_tree")), 45)
                other, pid = sibling(self.sway("-t", "get_tree"))
                if self.host == "aether":
                    second_shell = self.wait_for_aether_shell(pid)
                    time.sleep(2)
            self.sway(f"[con_id={other}]", "focus")
            self.wait("terminal lost focus", lambda s: s.get("focus") == -1, 25)
            self.focus()
            state = self.wait(f"refocused in {expected} mode", lambda s:
                              s.get("focus") == 1 and s["terminal"]["background"] == expected)
            assert all(state[k] == edited[k] for k in ("tick", "win", "text", "line", "column", "modified"))
            assert state["terminal"]["host_background"] == "light"
            self.capture("04-" + expected)
        self.type(":SpacemacsThemeDark")
        self.key("Return")
        self.wait("manual theme pauses follow", lambda s:
                  s.get("mode") == "n" and s["terminal"]["background"] == "dark" and not s["terminal"]["follow"])
        self.type(":JVideFollowTheme")
        self.key("Return")
        state = self.wait("follow pane without leaving Vim", lambda s:
                          s.get("mode") == "n" and s["terminal"]["background"] == "light" and s["terminal"]["follow"])
        assert all(state[k] == edited[k] for k in ("tick", "win", "text", "line", "column", "modified"))
        self.sway(f"[con_id={other}]", "focus")
        self.type("pwd > .second")
        self.key("Return")
        second = self.project / ".second"
        self.wait("new shell in project", lambda _: second.exists() and second.read_text().strip() == str(self.project))
        if self.host == "aether":
            self.close_aether_shell(other, second_shell)
        else:
            self.type("exit")
            self.key("Return")
        self.wait("close second shell", lambda _: not sibling(self.sway("-t", "get_tree")), 30)
        self.focus()

    def terminal_drag(self):
        # Measure both endpoints in the real viewport. A fallback Han font
        # on line 5 can make that row taller than the Latin-only line 4.
        left, y, band = self.paint_band("05-jvide", "343e4c", 240)
        self.type("8G")
        self.wait("locate drag endpoint", lambda s: s.get("line") == 8 and s["mode"] == "n")
        self.capture("drag-endpoint")
        _, end, _ = self.paint_band("drag-endpoint", "343e4c", 240)
        pitch = (end - y) / 4
        assert abs(pitch - band) <= max(3, band / 5), (pitch, band)
        self.type("4G5|")
        self.wait("return to drag origin", lambda s: (s.get("line"), s.get("column")) == (4, 5))
        if self.host == "aether":
            # Vim can acknowledge 4G before WebKit publishes the matching
            # mouse frame. Confirm the return is visible before pressing.
            self.capture("drag-origin")
            _, current, _ = self.paint_band("drag-origin", "343e4c", 240)
            assert abs(current - y) <= 2, (current, y)
        width, height = self.screenshot_size("05-jvide")
        x = left + round(8 * pitch)

        def move(action, row):
            self.send_pointer(f"{action} {x} {round(y + row * pitch)} {width} {height}")

        move("move", 0)
        time.sleep(.3)
        move("down", 0)
        try:
            self.wait("terminal press landed on line 4", lambda s:
                      s.get("mode") == "n" and s["line"] == 4 and s["column"] > 5)
            for row in range(1, 5):
                time.sleep(.1)
                move("move", row)
            held = self.wait("terminal drag across blank rows", lambda s:
                             s.get("mode") == "v" and s["anchor"] == 4 and s["line"] == 8)
        finally:
            move("up", 4)
        self.capture("05-selection")
        state = self.observe()
        self.check_terminal_release(held, state)
        assert (state["mode"], state["anchor"], state["line"], state["modified"]) == ("v", 4, 8, 0), state
        self.key("Escape")
        self.wait("leave visual", lambda s: s.get("mode") == "n")

    def terminal_flick(self, delta):
        for _ in range(6):
            self.send_pointer(f"finger {delta}")
            time.sleep(.012)
        self.send_pointer("finger 0")

    @staticmethod
    def terminal_position(state):
        fields = ("line", "column", "anchor", "first", "tick", "mode", "modified", "win", "enters", "panes")
        return tuple(state.get(k) for k in fields)

    def terminal_stable(self, label, mode):
        # Under software rendering the PTY may still be draining events
        # when the first movement arrives. Require live Vim samples with
        # unchanged positions and verify the result again after paint.
        last = None
        since = time.monotonic()
        stamp = 0
        # WebKit's application mouse reports cross IPC one at a time.
        quiet = 1.5 if self.host == "aether" else .85

        def settled(state):
            nonlocal last, since, stamp
            if state.get("sample", 0) <= stamp:
                return False
            stamp = state["sample"]
            sample = self.terminal_position(state)
            if sample != last:
                last, since = sample, time.monotonic()
            return state["mode"] == mode and time.monotonic() - since >= quiet

        return self.wait(label, settled, 10)

    def terminal_capture_still(self, name, before):
        self.capture(name)
        after = self.wait(f"{name} Vim heartbeat", lambda s: s.get("sample", 0) > before["sample"])
        assert self.terminal_position(before) == self.terminal_position(after), (before, after)
        return after

    def check_terminal_release(self, held, after):
        # A stationary Visual selection alone does not prove the host sent
        # the button-up report. Use the existing samples around each release.
        if self.terminal_splits and held["left_releases"] >= 0:
            assert after["left_releases"] == held["left_releases"] + 1, (
                "expected one Vim LeftRelease", held["left_releases"], after["left_releases"])
            self.terminal_metrics["visual_releases"] = after["left_releases"]

    def terminal_flick_and_drag(self):
        self.type("160Gzz0")
        start = self.wait("center terminal Vim", lambda s:
                          s.get("line") == 160 and abs(s["row"] - s["height"] // 2) <= 2)
        self.capture("07-center")
        width, height = self.screenshot_size("07-center")
        left, y, band = self.paint_band("07-center", "343e4c", 240)
        self.type("168G0")
        self.wait("calibrate grid", lambda s: s.get("line") == 168 and s["first"] == start["first"])
        self.capture("grid")
        _, end, _ = self.paint_band("grid", "343e4c", 240)
        pitch = (end - y) / 8
        assert abs(pitch - band) <= max(3, band / 5), (pitch, band)
        x = left + round(10 * pitch)

        def pointer(action, target):
            self.send_pointer(f"{action} {x} {round(target)} {width} {height}")

        pointer("move", end)
        time.sleep(.15)
        trace = self.project / "scroll.jsonl"
        trace.write_text("")
        self.terminal_flick(20)
        # One software-rendered frame may arrive long before the rest of
        # the burst. Wait for the expected travel before checking stability.
        rows = 120 * width / WAYLAND_SIZE[0] / pitch
        self.wait("finger moved terminal view", lambda s: s.get("first", 0) - start["first"] >= rows - 2)
        rest = self.terminal_stable("finger motion settled", "n")
        self.terminal_capture_still("08-settled", rest)
        assert not rest["modified"]
        steps = [json.loads(line) for line in trace.read_text().splitlines()]
        assert len({step[1] for step in steps}) >= 2, steps
        # Reject duplicate acceleration by the host or Vim. Allow for the
        # grid's rounding of partial rows on either end of the gesture.
        assert abs(rest["first"] - start["first"] - rows) <= 2, (steps, rows)
        assert rest["first"] + rest["margin"] <= rest["line"] <= rest["last"] - rest["margin"]
        _, rest_y, _ = self.paint_band("08-settled", "343e4c", 240)
        travel = start["first"] - rest["first"] + rest["line"] - start["line"]
        assert abs(rest_y - y - travel * pitch) <= 3, (rest_y, y, travel, pitch)
        self.terminal_flick(-20)
        self.wait("reverse finger motion", lambda s: s.get("first", 9999) < rest["first"])
        self.type("160Gzz0")
        origin = self.wait("keyboard takes over", lambda s:
                           s.get("line") == 160 and s["first"] == start["first"])
        self.capture("recentered")
        assert self.observe()["first"] == origin["first"]
        _, back_y, _ = self.paint_band("recentered", "343e4c", 240)
        assert abs(back_y - y) <= 2
        bottom = y + pitch * (origin["height"] - origin["row"])
        pointer("move", y)
        time.sleep(.12)
        pointer("down", y)
        try:
            self.wait("press after scroll", lambda s: s.get("line") == 160 and s["column"] > 1)
            pointer("move", y + pitch * 3)
            self.wait("drag starts on source", lambda s: s.get("mode") == "v" and s["anchor"] == 160)
            pointer("move", bottom)
            held = self.wait("held edge extends selection", lambda s:
                             s.get("mode") == "v" and s["anchor"] == 160 and s["line"] >= origin["last"] + 3)
        finally:
            pointer("up", bottom)
        still = self.terminal_stable("edge selection stopped on release", "v")
        self.check_terminal_release(held, self.terminal_capture_still("09-edge", still))
        assert still["mode"] == "v" and still["anchor"] == 160 and not still["modified"]
        assert still["first"] <= still["line"] <= still["last"] and still["line"] > origin["last"]
        self.key("Escape")
        self.wait("edge drag released", lambda s: s.get("mode") == "n")
        self.terminal_metrics["motion"] = {
            "logical_pixels": 120, "row_pixels": pitch, "top_before": start["first"],
            "top_after": rest["first"], "scroll_events": len(steps),
            "cursor_line": rest["line"], "original_bottom": origin["last"],
            "edge_selection": [still["anchor"], still["line"]], "top_on_release": still["first"],
        }

    def terminal_split_input(self):
        # Keep the source cursor eight rows above center. Its highlight and
        # the destination's centered line give the physical grid pitch, even
        # with fractional scaling and a WebKit sidebar or GTK decorations.
        self.type("104Gzz08k0")
        origin = self.wait("position split source", lambda s:
                           s.get("line") == 96 and s["row"] < s["height"] // 2 - 4)
        self.capture("split-origin")
        left_x, top, band = self.paint_band("split-origin", "343e4c", 240)
        self.type(" fj")
        self.wait("open split navigation", lambda s: s.get("go"))
        self.type(":160")
        preview = self.wait("preview split destination", lambda s:
                            any(line.startswith(">") and "# 0160" in line for line in s.get("go", [])))
        assert (preview["win"], preview["first"], preview["line"]) == (origin["win"], origin["first"], 96)
        self.key("ctrl+v")
        opened = self.wait("open line 160 in right split", lambda s:
                           s.get("panes") and s["line"] == 160 and s["mode"] == "n" and not s["go"]
                           and abs(s["row"] - s["height"] // 2) <= 2)
        left, right = opened["panes"]
        assert left["id"] == origin["win"] and right["id"] == opened["win"]
        assert left["buf"] == right["buf"] == origin["buf"] and left["line"] == 96
        assert left["first"] == origin["first"] and left["x"] < right["x"]
        assert left["y"] == right["y"] and left["height"] == right["height"]
        assert all(p["last"] - p["first"] + 1 == p["height"] for p in (left, right)), (left, right)
        self.terminal_capture_still("10-split-open", opened)
        width, height = self.screenshot_size("10-split-open")
        right_x, y, _ = self.paint_band("10-split-open", "343e4c", 160)
        pitch = (y - top) / (opened["row"] - origin["row"])
        cell = (right_x - left_x) / (right["x"] - left["x"])
        assert abs(pitch - band) <= max(3, band / 5) and .3 * pitch < cell < .85 * pitch, (pitch, band, cell)
        x = round(left_x + (left["gutter"] + 8.5) * cell)

        def pointer(action, target):
            self.send_pointer(f"{action} {x} {round(target)} {width} {height}")

        pointer("move", y)
        time.sleep(.2)
        self.terminal_flick(20)
        rows = 120 * width / WAYLAND_SIZE[0] / pitch
        self.wait("finger moved inactive left split", lambda s:
                  s.get("panes") and s["panes"][0]["first"] - left["first"] >= rows - 2)
        scrolled = self.terminal_stable("split scroll settled", "n")
        moved, peer = scrolled["panes"]
        travel = moved["first"] - left["first"]
        # Vim's default wheel action also scrolls an inactive split, but by
        # three rows per event. Check distance, cursor and transient focus.
        assert abs(travel - rows) <= 2 and moved["id"] == left["id"], (travel, rows)
        assert peer == right and scrolled["win"] == right["id"] and scrolled["enters"] == opened["enters"]
        self.terminal_capture_still("11-split-scroll", scrolled)
        current_x, current_y, _ = self.paint_band("11-split-scroll", "343e4c", 160)
        assert abs(current_x - right_x) <= 2 and abs(current_y - y) <= 2

        # Enter the hovered pane by clicking a known source row. Keep the
        # button down at its bottom edge; no synthetic motion after arrival.
        anchor = moved["first"] + opened["row"] - 1
        bottom = y + (left["height"] - opened["row"]) * pitch
        pointer("down", y)
        try:
            self.wait("click activates hovered split", lambda s:
                      s.get("win") == left["id"] and s["mode"] == "n" and s["line"] == anchor)
            pointer("move", y + 3 * pitch)
            self.wait("drag anchored in left split", lambda s:
                      s.get("mode") == "v" and s["anchor"] == anchor and s["line"] == anchor + 3)
            pointer("move", bottom)
            held = self.wait("split edge extends selection", lambda s:
                             s.get("mode") == "v" and s["anchor"] == anchor and s["line"] >= moved["last"] + 3)
        finally:
            pointer("up", bottom)
        edge = self.terminal_stable("split selection stopped on release", "v")
        selected, peer = edge["panes"]
        assert peer == right and edge["win"] == left["id"] and edge["enters"] == opened["enters"] + 1
        assert edge["anchor"] == anchor and moved["last"] < edge["line"] <= selected["last"]
        assert edge["tick"] == origin["tick"] and not edge["modified"]
        self.check_terminal_release(held, self.terminal_capture_still("12-split-edge", edge))
        self.key("Escape")
        self.wait("leave split selection", lambda s: s.get("mode") == "n")
        self.type(":only")
        self.key("Return")
        self.wait("restore source split", lambda s:
                  s.get("windows") == 1 and s["win"] == origin["win"] and not s["modified"])
        self.terminal_metrics["splits"] = {
            "logical_pixels": 120, "row_pixels": pitch, "cell_pixels": round(cell, 2),
            "scroll_rows": travel, "edge_selection": [anchor, edge["line"]],
            "focus": [s["win"] for s in (opened, scrolled, edge)],
            "open": opened["panes"], "scrolled": scrolled["panes"], "released": edge["panes"],
        }

    def terminal_ime(self):
        control = self.out / "ime"

        def cursor(boundary=None):
            log = self.out / "display.log"
            if boundary and self.host in ("aether", "anvil", "forge"):
                # GTK publishes the latest IM area on its next input event.
                # Use Insert CTRL-G u (undo break) to send a printable key
                # via IM without changing the caret or the buffer.
                offset = log.stat().st_size
                self.key("ctrl+g")
                self.type("u")
                committed = re.compile(
                    rb"zwp_text_input_v3([@#]\d+)\.set_cursor_rectangle\(.*?zwp_text_input_v3\1\.commit\(",
                    re.DOTALL)
                self.wait(f"GTK IM area on {boundary}",
                          lambda _: committed.search(log.read_bytes()[offset:]))
            # The compositor sees what the toolkit actually submitted. A
            # request only changes the candidate anchor on text_input.commit.
            trace = log.read_text(errors="replace")
            pending = {}
            last = None
            for obj, op, args in re.findall(
                    r"zwp_text_input_v3([@#]\d+)\.(set_cursor_rectangle|commit|disable|leave)\(([^)]*)\)",
                    trace):
                if op == "set_cursor_rectangle":
                    pending[obj] = tuple(map(int, args.split(",")))
                elif op == "commit":
                    if obj in pending:
                        last = obj, pending.pop(obj)
                else:
                    pending.pop(obj, None)
                    if last and last[0] == obj:
                        last = None
            assert last, "no active Wayland text-input cursor rectangle"
            # text-input uses surface coordinates. A tiled window can have
            # client-side shadows outside the visible output, even with no
            # Sway border. Ignore unrelated popups and use its fitted size.
            geometry = re.findall(
                rf"xdg_surface[@#]\d+\.set_window_geometry\((-?\d+), (-?\d+), "
                rf"{WAYLAND_SIZE[0]}, {WAYLAND_SIZE[1]}\)", trace)
            left, top = map(int, geometry[-1]) if geometry else (0, 0)
            owner, (x, y, width, height) = last
            return owner, (x - left, y - top, width, height)

        self.type("gg0i")
        origin = self.wait("IME at first line", lambda s:
                           s.get("mode") == "i" and (s["line"], s["column"]) == (1, 1))
        self.capture("ime-origin")
        owner, first = cursor("first line")
        left, top, _ = self.paint_band("ime-origin", "343e4c", 240)
        self.key("Escape")
        self.wait("IME leave first line", lambda s: s.get("mode") == "n")
        self.type("5GA")
        insert = self.wait("IME after wide characters", lambda s:
                           s.get("mode") == "i" and s["line"] == 5 and s["text"].endswith("中文")
                           and s["column"] == len(s["text"].encode()) + 1)
        self.capture("ime-insert")
        field, start = cursor("Chinese suffix")
        _, y, _ = self.paint_band("ime-insert", "343e4c", 240)
        scale = self.screenshot_size("ime-insert")[0] / WAYLAND_SIZE[0]
        pitch = (y - top) / 4
        columns = insert["screen_column"] - origin["screen_column"]
        assert columns == len(insert["text"]) + 2, (columns, insert["text"])
        cell = (start[0] - first[0]) * scale / columns
        assert owner == field and pitch > 0 and .30 * pitch < cell < .85 * pitch, (first, start, pitch)
        assert abs(first[0] * scale - left - (origin["screen_column"] - 1) * cell) < cell, (first, left)
        for rect, row in [(first, top), (start, y)]:
            assert abs((rect[1] + rect[3] / 2) * scale - row) < pitch / 3, (rect, row, scale)
        self.checks.append("Wayland candidate anchor follows the terminal caret")

        (control / "start").touch()
        self.wait("Wayland terminal preedit", lambda _: (control / "preedit").exists())
        self.capture("ime-preedit")
        preedit = self.observe()
        assert all(preedit[k] == insert[k] for k in ("text", "tick", "column", "line", "mode", "modified"))
        field, active = cursor()
        # Ember draws a decorated composition box one row below the caret.
        # Inline hosts anchor at the PTY caret or at the end of 'ni'.
        floating = self.host == "ember"
        offset = (active[0] - start[0]) * scale / cell
        if self.host in ("anvil", "forge"):
            assert 1.5 <= offset <= 2.5, (start, active, offset)
        elif floating:
            assert 2 <= offset <= 5, (start, active, offset)
        else:
            assert -.25 <= offset <= 2.5, (start, active, offset)
        assert field == owner, (owner, field)
        middle = (active[1] + active[3] / 2) * scale
        assert abs(middle - y - (pitch if floating else 0)) < .4 * pitch, (start, active)

        # The input method can publish 'preedit' even if the host drops it.
        # Check actual paint by the candidate anchor, excluding the blinking caret.
        x = round(start[0] * scale + .6 * cell)
        region = f"{round(cell * (3 if floating else 1.4))}x{round(pitch)}+{x}+{round(middle - pitch / 2)}"

        def pixels(name):
            return subprocess.check_output(["convert", str(self.out / f"{name}.png"), "-crop", region,
                                            "-depth", "8", "gray:-"], env=self.env, timeout=8)

        before, during = pixels("ime-insert"), pixels("ime-preedit")
        changed = sum(abs(a - b) > 48 for a, b in zip(before, during))
        assert len(before) == len(during) and changed > max(6, .025 * len(before)), (region, changed)
        self.checks.append("visible preedit without editing the buffer")
        (control / "commit").touch()
        committed = self.wait("single terminal Chinese IME commit", lambda s:
                              (control / "committed").exists() and s.get("mode") == "i" and s["line"] == 5
                              and s["text"] == insert["text"] + "你" and s["column"] == insert["column"] + 3)
        self.capture("ime-commit")
        self.key("Escape")
        normal = self.wait("leave terminal IME", lambda s: s.get("mode") == "n")
        assert normal["text"] == committed["text"] and normal["line"] == 5
        self.key("u")
        self.wait("undo one terminal IME commit", lambda s:
                  s.get("text") == insert["text"] and s["line"] == 5 and not s["modified"])
        self.terminal_metrics["ime"] = dict(first=first, insert=start, preedit=active,
                                            preedit_offset_cells=round(offset, 2), changed_pixels=changed)

    def wait_for_cursorline(self, name, ready):
        # A Vim acknowledgement can arrive before the compositor presents
        # the corresponding frame, especially on a software-rendered output.
        deadline = time.monotonic() + 8
        while True:
            self.capture(name)
            left, y, pitch = self.paint_band(name, "202e40", 240)
            if ready(y, pitch):
                return left, y, pitch
            if time.monotonic() >= deadline:
                raise AssertionError((name, y, pitch))

    def precision_input(self):
        # All coordinates here are screenshot pixels. Send the actual output
        # extent to the compositor, which converts to logical coordinates once.
        self.type("60Gzz0")
        self.wait("center on source", lambda s: s.get("line") == 60 and s["first"] > 1, 30)

        def centered_on_screen(y, _):
            _, height = self.screenshot_size("center")
            return height // 3 < y < 2 * height // 3

        left, center_y, center_pitch = self.wait_for_cursorline("center", centered_on_screen)
        centered = self.observe()
        width, height = self.screenshot_size("center")
        # Start inside the source even when a sidebar precedes the gutter.
        x = left + 7 * center_pitch
        send = self.send_pointer

        def move(action, y):
            send(f"{action} {x} {y} {width} {height}")

        move("move", center_y)
        time.sleep(.1)
        for _ in range(10):
            send("finger 8")
            time.sleep(.016)
        send("finger 0")
        self.wait("finger scroll", lambda s: s.get("first", 0) > centered["first"])
        # Leave enough time for the bounded coast and any pending Vim reply.
        time.sleep(1.5)
        scrolled = self.observe()
        self.capture("rest")
        assert self.observe()["first"] == scrolled["first"] and not scrolled["modified"]
        _, rest_y, _ = self.paint_band("rest", "202e40", 240)
        # The source caret may have crossed scrolloff. Account for its row
        # change when measuring how far the text travelled after 80 input px.
        travel = center_y - rest_y + (scrolled["line"] - centered["line"]) * center_pitch
        self.key("j")
        self.wait("key after lift", lambda s: s.get("line") == scrolled["line"] + 1)
        self.type("60Gzz0")
        self.wait("return to source", lambda s: s.get("line") == 60 and s["first"] == centered["first"])
        # Let the keyboard transition finish before a precise adjustment.
        self.wait_for_cursorline("recenter", lambda y, _: y == center_y)
        # WebKit maps the finger axis to a browser wheel distance before
        # dispatch. Use a smaller input to keep that adjustment below a row.
        nudge = 1.0 if self.host == "aether" else 3.5
        send(f"finger {nudge}")
        send("finger 0")
        _, y, pitch = self.wait_for_cursorline(
            "partial", lambda y, pitch: 0 < center_y - y < pitch)
        displacement = center_y - y
        # This strip belongs to line 60 on screen but would hit line 59
        # if the host forgot to apply its fractional offset to the pointer.
        old_top = center_y - (center_pitch - 1) // 2
        new_top = y - (pitch - 1) // 2
        if self.host != "aether":
            assert abs(displacement - nudge * width / WAYLAND_SIZE[0]) <= 1.5, (displacement, width)
        press_y = (old_top + new_top) // 2
        move("move", press_y)
        time.sleep(.1)
        move("down", press_y)
        try:
            time.sleep(.1)
            for row in range(1, 4):
                move("move", y + pitch * row)
                time.sleep(.1)
            self.wait("fractional drag across blank row", lambda s:
                      s.get("mode") == "v" and s["anchor"] == 60 and s["line"] == 63)
        finally:
            move("up", y + pitch * 3)
        self.capture("drag")
        drag = self.observe()
        assert (drag["anchor"], drag["line"], drag["mode"]) == (60, 63, "v")
        self.key("Escape")
        self.wait("release selection", lambda s: s.get("mode") == "n")
        self.type("0i")
        insert = self.wait("insert at line start", lambda s: s.get("mode") == "i" and s["column"] == 1)
        control = self.out / "ime"
        (control / "start").touch()
        self.wait("Wayland preedit", lambda _: (control / "preedit").exists())
        self.capture("preedit")
        preedit = self.observe()
        assert all(preedit[k] == insert[k] for k in ("text", "tick", "column", "line", "mode"))
        (control / "commit").touch()
        committed = self.wait("single Chinese commit", lambda s: (control / "committed").exists()
                              and s.get("text") == "你" + insert["text"] and s["column"] == 4)
        self.capture("committed")
        self.key("Escape")
        normal = self.wait("return to normal", lambda s: s.get("mode") == "n")
        assert normal["text"] == committed["text"] and normal["line"] == insert["line"]
        self.key("u")
        self.wait("undo entire commit", lambda s: s.get("line") == insert["line"] and
                  s["text"] == insert["text"] and not s["modified"])
        self.finish(dict(committed, output=[width, height], first_before=centered["first"],
                         input_logical_pixels=80, travel_pixels=travel,
                         first_after=scrolled["first"], adjustment_logical_pixels=nudge,
                         partial_pixels=displacement, row_pixels=pitch,
                         drag=[drag["anchor"], drag["line"]]))

    def sway(self, *args):
        return json.loads(subprocess.check_output(["swaymsg", "-r", *args], env=self.env, timeout=5))

    def mapped(self, _):
        def walk(node):
            if node.get("pid") and node.get("app_id") and node.get("visible") and node["rect"]["width"] > 500:
                self.window, self.pid = node["id"], node["pid"]
                return True
            return any(walk(child) for child in node.get("nodes", []) + node.get("floating_nodes", []))

        # The IPC socket may exist before headless Sway can serve its
        # first tree. The upper bound comes from the mapped-window wait.
        try:
            return walk(self.sway("-t", "get_tree"))
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired):
            return False

    def focus(self):
        self.sway(f"[con_id={self.window}]", "focus")

    def window_pid(self):
        return self.pid

    def key(self, chord):
        *modifiers, key = chord.split("+")
        args = ["wtype", "-s", "70"]
        for modifier in modifiers:
            args.extend(["-M", modifier])
        args.extend(["-k", key])
        for modifier in reversed(modifiers):
            args.extend(["-m", modifier])
        subprocess.run(args, env=self.env, timeout=6, check=True)

    def type(self, text):
        subprocess.run(["wtype", "-s", "70", "-d", "45", text], env=self.env, timeout=8, check=True)

    def capture(self, name):
        # Vim can acknowledge the new selection several composited frames
        # before the software renderer finishes painting a scaled canvas.
        delay = 0.75 if self.input_fixtures or self.peek or self.calls or self.host == "aether" else 0.28
        if self.terminal:
            delay = 4
        elif (self.peek or self.calls) and self.host == "aether":
            delay = 4
        elif self.calls and self.host in ("ember", "forge"):
            delay = 7
        elif self.calls:
            # The palette and hierarchy can both paint a loading state
            # before the requested rows, even when the frame has changed.
            delay = 4
        time.sleep(delay)
        path = self.out / f"{name}.png"
        for attempt in range(4):
            subprocess.run(["grim", str(path)], env=self.env, timeout=7, check=True)
            if self.terminal and self.input_fixtures and self.host == "aether":
                # Headless WebKit can present only the cursor against black
                # between two complete frames. Never measure that partial
                # frame as a drag endpoint or as a change in the preedit.
                visible = float(subprocess.check_output(
                    ["convert", str(path), "-colorspace", "Gray", "-threshold", "0",
                     "-format", "%[fx:mean]", "info:"], env=self.env, timeout=8))
                if visible < 0.01:
                    if attempt == 3:
                        raise AssertionError(f"Incomplete Wayland frame at {name}: {visible:.2%} nonblack")
                    print(f"Waiting for complete Wayland frame at {name}: {visible:.2%} nonblack", flush=True)
                    time.sleep(0.5)
                    continue
            if not self.calls:
                return
            # Every hierarchy step changes the visible picker. A duplicate
            # capture means the compositor still has the previous frame.
            frame = path.read_bytes()
            if frame != getattr(self, "_last_call_frame", None):
                self._last_call_frame = frame
                return
            time.sleep(0.5)
        raise AssertionError(f"Unchanged Wayland call hierarchy frame at {name}")

    def seed_clipboard(self):
        if shutil.which("wl-copy", path=self.env["PATH"]):
            subprocess.run(["wl-copy", "wrong-paste"], env=self.env, check=True, timeout=5,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def wait_socket(directory, pattern, process):
    for _ in range(120):
        socket = next((item for item in directory.glob(pattern) if item.is_socket()), None)
        if socket:
            return socket
        if process.poll() is not None:
            break
        time.sleep(0.05)
    raise RuntimeError(f"Private display service did not create {pattern}")


def run_wayland(args, out, env, binary, *, window_factory=WaylandWindow, size=None):
    # Keep Unix socket names short even when the output directory is deep.
    with contextlib.ExitStack() as stack:
        private_workspace(stack, env, binary)
        runtime = Path(stack.enter_context(tempfile.TemporaryDirectory(prefix="jvide-wl-", dir="/tmp")))
        env.update(GDK_BACKEND="wayland", WINIT_UNIX_BACKEND="wayland", XDG_SESSION_TYPE="wayland",
                   GTK_IM_MODULE="wayland", GIO_USE_VFS="local", XDG_RUNTIME_DIR=str(runtime),
                   DBUS_SESSION_BUS_ADDRESS=f"unix:path={runtime}/bus")
        # The documents portal can keep a private FUSE mount briefly after
        # D-Bus exits. Keep service files outside the short-lived socket dir.
        bus_env = dict(env, XDG_RUNTIME_DIR=str(out / "runtime"))
        dbus = stack.enter_context(child(["dbus-daemon", "--session", "--nofork", "--nopidfile",
                                         "--address=" + env["DBUS_SESSION_BUS_ADDRESS"]],
                                        bus_env, out, out / "bus.log"))
        wait_socket(runtime, "bus", dbus)
        if args.host == "aether" and not args.input_fixtures and not args.terminal:
            # Start the registry before WebKit creates its document. Never
            # route accessibility reads to the user's existing session.
            for key in ("DISPLAY", "WAYLAND_DISPLAY", "AT_SPI_BUS_ADDRESS"):
                os.environ.pop(key, None)
            os.environ.update(env, GTK_A11Y="atspi")
            import gi

            gi.require_version("Atspi", "2.0")
            from gi.repository import Atspi, Gio, GLib

            bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
            result = bus.call_sync("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress", None,
                                   GLib.VariantType.new("(s)"), Gio.DBusCallFlags.NONE, 5000, None)
            os.environ["AT_SPI_BUS_ADDRESS"] = result.unpack()[0]
            env.update(AT_SPI_BUS_ADDRESS=os.environ["AT_SPI_BUS_ADDRESS"], GTK_A11Y="atspi")
            Atspi.init()
        config = out / "sway.conf"
        width, height = (round(value * args.scale) for value in (size or WAYLAND_SIZE))
        config.write_text(f"xwayland disable\noutput * resolution {width}x{height} scale {args.scale}\n"
                          "seat seat0 fallback true\ndefault_border none\n")
        sway_env = dict(env, WLR_BACKENDS="headless", WLR_RENDERER="pixman", WLR_LIBINPUT_NO_DEVICES="1")
        if args.terminal_ime:
            sway_env["WAYLAND_DEBUG"] = "server"
        compositor = stack.enter_context(child(
            ["sway", "--unsupported-gpu", "-c", str(config)],
            sway_env, out, out / "display.log"))
        env.update(WAYLAND_DISPLAY=wait_socket(runtime, "wayland-*", compositor).name,
                   SWAYSOCK=str(wait_socket(runtime, "sway-ipc.*.sock", compositor)))
        # Retain a keyboard on the seat while each short-lived wtype call exits.
        stack.enter_context(child(["wtype", "-s", "600000", "-k", "F24"], env, out, out / "seat.log"))
        window = window_factory(args, out, env)
        if args.input_fixtures and (not args.terminal or args.terminal_ime):
            control = out / "ime"
            control.mkdir(mode=0o700)
            stack.enter_context(child([args.input_fixtures / "native-ime-client", control],
                                      env, out, out / "ime.log"))
        if args.input_fixtures:
            window.pointer = stack.enter_context(subprocess.Popen(
                [args.input_fixtures / "native-pointer"], env=env, cwd=out,
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True))
            pipe = window.pointer.stdout
            if not select.select([pipe], [], [], 5)[0] or pipe.readline() != "ready\n":
                raise RuntimeError("Private Wayland pointer did not start")
        if args.input_fixtures and (not args.terminal or args.terminal_ime):
            for _ in range(100):
                if (control / "connected").exists():
                    break
                time.sleep(.05)
            else:
                raise RuntimeError("Private Wayland input method did not start")
        window.run(binary)


def prepare(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host", choices=HOSTS)
    target = parser.add_mutually_exclusive_group()
    target.add_argument("--binary", type=Path)
    target.add_argument("--launcher", action="store_true", help="use the optimized local JVide host")
    parser.add_argument("--setup", action="store_true", help="start without test configuration")
    parser.add_argument("--debug", action="store_true", help="step into the failing pytest test with debugpy")
    parser.add_argument("--calls", action="store_true", help="exercise native call hierarchy with Pyright")
    parser.add_argument("--peek", action="store_true", help="exercise Peek, native resume and checked cross-file replacement")
    parser.add_argument("--motion", action="store_true", help="test X11 navigation, dragging and Pyright menu input")
    parser.add_argument("--direct-actions", action="store_true", help="exercise test, log, failure or debug, and Git actions on native results")
    parser.add_argument("--wayland", action="store_true", help="use a private Wayland compositor instead of Xvfb")
    parser.add_argument("--input-fixtures", type=Path,
                        help="Wayland clients directory (native-pointer only for --terminal without --terminal-ime)")
    parser.add_argument("--scale", type=float, default=1, help="Wayland output scale (1 to 3)")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--embedded", action="store_true", help="type vim in a managed shell")
    parser.add_argument("--terminal", action="store_true", help="open a plain shell and exercise terminal Vim and jvide")
    parser.add_argument("--terminal-light", action="store_true", help="verify a light shell and the host chooser")
    parser.add_argument("--terminal-motion", action="store_true", help="test finger scrolling and held edge drag in terminal Vim")
    parser.add_argument("--terminal-splits", action="store_true", help="test hover scrolling and held edge drag across Vim splits")
    parser.add_argument("--terminal-colors", action="store_true", help="check live colors and picker in terminal Vim")
    parser.add_argument("--terminal-ui", action="store_true", help="test the ordinary shell's buffer bar and navigation menus")
    parser.add_argument("--terminal-explorer", action="store_true", help="test file tree, reopen and status line navigation in terminal Vim")
    picker = parser.add_mutually_exclusive_group()
    picker.add_argument("--terminal-picker-ui", action="store_const", dest="terminal_picker",
                        const="picker_ui", help="test clickable titles and previews in terminal Vim")
    picker.add_argument("--terminal-preview-search", action="store_const", dest="terminal_picker",
                        const="preview_search", help="search and choose preview locations in terminal Vim")
    picker.add_argument("--terminal-preview-colors", action="store_const", dest="terminal_picker",
                        const="preview_colors", help="preview, copy and adjust colors from terminal Vim pickers")
    picker.add_argument("--terminal-preview-jump", action="store_const", dest="terminal_picker",
                        const="preview_jump", help="jump to addresses, tabs and Finder results in terminal Vim")
    picker.add_argument("--terminal-preview-browse", action="store_const", dest="terminal_picker",
                        const="preview_browse", help="browse sibling files and enlarge a Finder preview in terminal Vim")
    parser.add_argument("--terminal-ime", action="store_true", help="verify the ordinary shell's Wayland IME")
    parser.add_argument("--shell-launcher", action="store_true", help="type jvide in a managed shell")
    args = parser.parse_args(argv)
    if args.terminal_ime and not (args.terminal and args.input_fixtures and args.wayland):
        parser.error("--terminal-ime requires --terminal --wayland --input-fixtures DIR")
    if args.terminal_motion and not (args.terminal and args.wayland and args.input_fixtures):
        parser.error("--terminal-motion requires --terminal --wayland --input-fixtures")
    if args.terminal_splits and not (args.terminal and args.wayland and args.input_fixtures):
        parser.error("--terminal-splits requires --terminal --wayland --input-fixtures DIR")
    if args.terminal_picker:
        scenario = "--terminal-" + args.terminal_picker.replace("_", "-")
        if not (args.terminal and args.wayland and args.input_fixtures):
            parser.error(f"{scenario} requires --terminal --wayland --input-fixtures DIR")
        if any((args.terminal_colors, args.terminal_explorer, args.terminal_ui, args.terminal_motion,
                args.terminal_splits, args.terminal_ime)):
            parser.error(f"{scenario} uses its own project")
    if args.terminal_colors:
        if not (args.terminal and args.wayland and args.input_fixtures):
            parser.error("--terminal-colors requires --terminal --wayland --input-fixtures DIR")
        if args.terminal_ui or args.terminal_explorer or args.terminal_motion or args.terminal_splits or args.terminal_ime:
            parser.error("--terminal-colors uses its own project")
    if args.terminal_ui:
        if not (args.terminal and args.wayland and args.input_fixtures):
            parser.error("--terminal-ui requires --terminal --wayland --input-fixtures DIR")
        if args.terminal_motion or args.terminal_splits or args.terminal_ime:
            parser.error("--terminal-ui uses its own two-file project")
    if args.terminal_explorer:
        if not (args.terminal and args.wayland and args.input_fixtures):
            parser.error("--terminal-explorer requires --terminal --wayland --input-fixtures DIR")
        if args.terminal_ui or args.terminal_motion or args.terminal_splits or args.terminal_ime:
            parser.error("--terminal-explorer uses its own project")
    if args.terminal_light and (not args.terminal or args.input_fixtures):
        parser.error("--terminal-light requires --terminal without --input-fixtures")
    if args.terminal and any((args.launcher, args.embedded, args.shell_launcher, args.calls, args.motion,
                              args.debug, args.peek, args.setup, args.direct_actions)):
        parser.error("--terminal exercises a standalone shell without the IDE")
    if not 1 <= args.scale <= 3 or (not args.wayland and args.scale != 1):
        parser.error("--scale requires --wayland and a value from 1 to 3")
    if args.calls:
        if args.peek or args.motion or args.input_fixtures or args.debug or args.setup or args.direct_actions:
            parser.error("--calls uses its own project")
        args.pyright = shutil.which("pyright-langserver")
        if not args.pyright:
            parser.error("--calls requires pyright-langserver on PATH")
    if args.peek:
        if args.motion or args.input_fixtures or args.debug or args.setup or args.direct_actions:
            parser.error("--peek uses its own project")
        if not shutil.which("rg"):
            parser.error("--peek requires ripgrep")
    if args.input_fixtures:
        if not args.wayland or args.motion or args.debug or args.direct_actions or args.setup:
            parser.error("--input-fixtures uses its own --wayland project")
        args.input_fixtures = args.input_fixtures.resolve(strict=True)
        tools = ("native-pointer",) if args.terminal and not args.terminal_ime else ("native-ime-client", "native-pointer")
        for tool in tools:
            if not os.access(args.input_fixtures / tool, os.X_OK):
                parser.error(f"Missing executable {tool} in --input-fixtures")
        if not shutil.which("convert"):
            parser.error("--input-fixtures requires ImageMagick convert")
    if args.shell_launcher:
        args.embedded = True
    if args.motion:
        if args.wayland or args.debug or args.direct_actions or args.setup:
            parser.error("--motion uses its own X11 project and language server")
        args.pyright = shutil.which("pyright-langserver")
        if not args.pyright:
            parser.error("--motion requires pyright-langserver on PATH")
        if not shutil.which("convert"):
            parser.error("--motion requires ImageMagick convert on PATH")
    if not __debug__:
        parser.error("Assertions must be enabled")
    out = args.output.resolve()
    cache = Path(os.getenv("XDG_CACHE_HOME") or Path.home() / ".cache")
    name = "tauri-terminal-lab" if args.host == "aether" else args.host
    binary = args.binary or cache / "jvide/terminal-dev" / args.host / "debug" / name
    if args.launcher:
        binary = ROOT / "target/terminals" / args.host / "current" / args.host
    binary = binary.resolve(strict=True)
    out.mkdir(mode=0o700, parents=True, exist_ok=False)
    for folder in ("home", "config", "state", "data", "cache", "runtime", "project"):
        (out / folder).mkdir(mode=0o700)
    vim = os.getenv("VIM9_TEST_VIM") or shutil.which("vim", path="/usr/local/bin:/usr/bin:/bin")
    if not vim:
        parser.error("Set VIM9_TEST_VIM to an absolute Vim 9.1+ binary")
    env = {
        "HOME": str(out / "home"), "SHELL": "/bin/bash", "PATH": f"{Path(vim).parent}:/usr/local/bin:/usr/bin:/bin",
        "LANG": "C.UTF-8", "XDG_CONFIG_HOME": str(out / "config"), "XDG_DATA_HOME": str(out / "data"),
        "XDG_RUNTIME_DIR": str(out / "runtime"), "XDG_CACHE_HOME": str(out / "cache"),
        "XDG_STATE_HOME": str(out / "state"), "JTERM_VIM9_BIN": vim,
        "VIMRC_SKIP_UPDATE_CHECK": "1", "PYTEST_DISABLE_PLUGIN_AUTOLOAD": "1",
        "GDK_BACKEND": "x11", "GSK_RENDERER": "cairo", "GTK_A11Y": "none",
        "WGPU_BACKEND": "gl", "LIBGL_ALWAYS_SOFTWARE": "1", "WINIT_UNIX_BACKEND": "x11",
        "WEBKIT_DISABLE_DMABUF_RENDERER": "1",
    }
    if (args.calls or args.motion) and (node := shutil.which("node")):
        # The npm entry point uses /usr/bin/env node, which may live
        # outside the standard system directories in the private session.
        env["PATH"] += os.pathsep + str(Path(node).parent)
    if args.terminal:
        (out / "home/.vimrc").symlink_to(ROOT / ".vimrc")
        # An explicit Vim may be named vim.nox, or be installed alongside
        # another default Vim. Both interactive commands must use that file.
        selected = Path(vim).resolve(strict=True)
        (out / "bin").mkdir(mode=0o700)
        (out / "bin/vim").symlink_to(selected)
        if args.terminal_light:
            # Exercise host discovery as if installed in this private PATH.
            (out / "bin" / args.host).symlink_to(binary)
        # Login shells can replace the inherited PATH. Install the fixture
        # launcher for both login and interactive Bash in this private home.
        (out / "home/.bash_profile").write_text('export PATH="$TEST_PATH"\n')
        (out / "home/.bashrc").symlink_to(".bash_profile")
        env["PATH"] = f"{ROOT}/utils:{out}/bin:" + env["PATH"]
        env.update(TEST_TERMINAL="1", TEST_PATH=env["PATH"])
    elif not args.launcher:
        env.update(VIMINIT="execute 'source ' . fnameescape($JTERM_VIM9_VIMRC)", JTERM_VIM9_VIMRC=str(ROOT / ".vimrc"))
    if args.shell_launcher:
        env["PATH"] = f"{ROOT}/utils:" + env["PATH"]
    if not args.input_fixtures and not args.peek and not args.calls and not args.terminal:
        subprocess.run([sys.executable, "-m", "pytest", "--version"], env=env, cwd=out, check=True)
    return args, out, env, binary


def main():
    args, out, env, binary = prepare()
    if args.wayland:
        run_wayland(args, out, env, binary)
        return
    with (contextlib.ExitStack() as cleanup, tempfile.TemporaryFile() as display,
          child(["Xvfb", "-displayfd", str(display.fileno()), "-nolisten", "tcp", "-screen", "0",
                 "1600x1000x24"], env, out, out / "display.log", pass_fds=(display.fileno(),)) as server):
        private_workspace(cleanup, env, binary)
        for _ in range(100):
            number = os.pread(display.fileno(), 24, 0).strip()
            if number.isdigit():
                break
            if server.poll() is not None:
                raise RuntimeError("Xvfb failed to start")
            time.sleep(0.05)
        else:
            raise RuntimeError("No private X display")
        env["DISPLAY"] = ":" + number.decode()
        Window(args, out, env).run(binary)


if __name__ == "__main__":
    main()
