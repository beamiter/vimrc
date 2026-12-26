#!/usr/bin/env python3
"""Host -> Vim focus and Vim -> host shell handoff through real PTYs."""
import fcntl
import json
import os
import pty
import re
import shutil
import signal
import struct
import subprocess
import tempfile
import termios
import time
import unittest
from pathlib import Path

from terminal_cursor import ROOT, VIM, read_until

HOSTS = ("anvil", "forge", "ember", "frost", "aether")
FOCUS_ON, FOCUS_OFF = b"\x1b[?1004h", b"\x1b[?1004l"
PROBE = """#!/usr/bin/env python3
import json, os, sys
with open(os.environ["LOG"], "a") as log:
    print(json.dumps([sys.argv, {k: v for k, v in os.environ.items() if k.startswith("JTERM_") or k in ("NVIM", "STY", "TMUX", "ZELLIJ")}]), file=log)
"""


class Host(unittest.TestCase):
    def launch(self, host, before="", colors=False, local="", **extra):
        temp = tempfile.TemporaryDirectory(prefix="jvide-host-")
        self.addCleanup(temp.cleanup)
        home = Path(temp.name)
        self.project = home / "-目录 # | $(touch BAD)\\"
        self.source = self.project / "src" / "text.txt"
        self.source.parent.mkdir(parents=True)
        self.source.write_text("initial\n")
        (self.project / "pyproject.toml").touch()
        self.log = home / "windows"
        for name in HOSTS:
            program = home / name
            program.write_text(PROBE)
            program.chmod(0o700)
        env = dict(HOME=temp.name, PATH=temp.name + os.pathsep + os.environ["PATH"],
                   LANG="C.UTF-8", TERM_PROGRAM=host, LOG=str(self.log),
                   TERM="xterm-256color", JTERM_JVIDE_TUI="title-v1",
                   VIMRC_SKIP_PLUGINS="1", VIMRC_SKIP_UPDATE_CHECK="1")
        env.update(extra)
        (home / ".vimrc.before").write_text(before + "\n")
        (home / ".vimrc.local").write_text(local + r"""
autocmd VimEnter * call echoraw('[vim-ready]')
autocmd FocusLost * call echoraw('[focus-out]')
autocmd FocusGained * call echoraw('[focus-in]')
""")
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 28, 105, 0, 0))
        self.fd = master
        try:
            self.proc = subprocess.Popen(
                [VIM, "-Nu", str(ROOT / ".vimrc"), "-n", "-i", "NONE",
                 "--cmd", "set t_u7= t_RV= t_RF=" + ("" if colors else " t_RB="), "--", str(self.source)],
                env=env, cwd=home, stdin=slave, stdout=slave, stderr=slave)
        finally:
            os.close(slave)
        self.addCleanup(self.proc.wait, 5)
        self.addCleanup(self.proc.kill)
        return read_until(master, b"[vim-ready]")

    def send(self, keys, marker):
        os.write(self.fd, keys)
        return read_until(self.fd, marker)

    def quit(self):
        result = self.send(b":qa!\r", None)
        self.assertEqual(self.proc.wait(timeout=5), 0, result[-500:])
        return result

    def test_project_and_file_directory_are_literal_and_host_local(self):
        with tempfile.TemporaryDirectory() as scratch:
            # A private checkout keeps local development bundles out of PATH resolution.
            root = Path(scratch) / "JVide"
            (root / "utils").mkdir(parents=True)
            shutil.copy2(ROOT / "utils/jvide", root / "utils/jvide")
            self.launch("aether-kitty", TMUX="old", STY="old", NVIM="old", ZELLIJ="old",
                        JTERM_VIM9_HOST_TOKEN="test", JTERM_VIM9_FRONTEND="old")
            self.send(f":let g:jvide_root = '{root}' | call echoraw('[set-up]')\r".encode(), b"[set-up]")
            for i, name in enumerate(("aether", "forge", "anvil", "ember", "frost")):
                command = " vt" if not i else f":JVideTerminal! {name}\r"
                self.send(command.encode() + b":call echoraw('[done]')\r", b"[done]")
                until = time.monotonic() + 6
                while time.monotonic() < until and (
                        not self.log.exists() or len(self.log.read_text().splitlines()) <= i):
                    time.sleep(.02)
                self.assertTrue(self.log.exists(), "no host window requested")
                self.assertGreater(len(self.log.read_text().splitlines()), i, name)
                argv, env = json.loads(self.log.read_text().splitlines()[i])
                self.assertEqual(Path(argv[0]).name, name)
                self.assertEqual(argv[1:], ["--terminal", "--", str(self.source.parent if i else self.project)])
                self.assertEqual(env, {"JTERM_VIM9_AUTO_GUI": "0"})
            self.send(b":JVideTerminal invalid\r:let b:vimrc_remote_read = {'pending': 1}\r"
                      b":JVideTerminal forge\r:call echoraw('[blocked]')\r", b"[blocked]")
            self.quit()
            self.assertEqual(len(self.log.read_text().splitlines()), len(HOSTS))
            self.assertFalse((self.log.parent / "BAD").exists())

    def test_user_command_and_key_keep_ownership_after_reload(self):
        self.launch("anvil", r"""
command! JVideTerminal call echoraw('[personal-command]')
nnoremap <Space>vt <Cmd>call echoraw('[personal-mapping]')<CR>
command! JVideTerminals call echoraw('[personal-menu]')
nnoremap <Space>vT <Cmd>call echoraw('[personal-picker]')<CR>
""")
        self.send(b":JVideReload\r:JVideTerminal\r", b"[personal-command]")
        self.send(b" vt", b"[personal-mapping]")
        self.send(b":JVideTerminals\r", b"[personal-menu]")
        self.send(b" vT", b"[personal-picker]")
        self.quit()
        self.assertFalse(self.log.exists())

    def test_chooser_rechecks_the_displayed_root_before_launch(self):
        self.launch("forge", JTERM_JVIDE_BACKGROUND="light")
        root = self.log.parent / "JVide"
        (root / "utils").mkdir(parents=True)
        shutil.copy2(ROOT / "utils/jvide", root / "utils/jvide")
        self.send(b":let g:jvide_root = $HOME .. '/JVide'\r vT", "项目根目录".encode())
        (self.source.parent / "pyproject.toml").touch()
        self.send(b"\r", "目标目录已变化".encode())
        self.send(b":JVideTerminals!\r", "文件目录".encode())
        self.send(b"1\r:call echoraw('source=' .. expand('%:t'))\r", b"source=text.txt")
        until = time.monotonic() + 6
        while time.monotonic() < until and not (self.log.exists() and self.log.read_text()):
            time.sleep(.02)
        self.quit()
        argv, env = json.loads(self.log.read_text())
        self.assertEqual(Path(argv[0]).name, "anvil")
        self.assertEqual(argv[1:], ["--terminal", "--", str(self.source.parent)])
        self.assertEqual(env, {"JTERM_VIM9_AUTO_GUI": "0"})

    def test_copy_location_is_one_literal_argument_in_a_new_shell(self):
        self.launch("aether")
        home = self.log.parent
        path = self.source.with_name("it's $(touch BAD) | 定价.py:42")
        path.write_text("first\n中文\n")
        (home / "jvide").write_text(PROBE)
        (home / "jvide").chmod(0o700)
        self.send((':execute "edit " .. fnameescape(expand("%:p:h") .. "/' + path.name
                   + '")\rG0lA dirty\x1b0l vT').encode(), "项目根目录".encode())
        self.send(b"y", "仅打开磁盘版本".encode())
        self.send(b"\t", "文件目录".encode())
        self.send(b"\x1b:call writefile([getreg('\"')], 'command') | call echoraw('[done]')\r", b"[done]")
        self.quit()
        self.assertFalse(self.log.exists())
        command = (home / "command").read_text().rstrip("\n")
        self.assertNotIn("\n", command)
        subprocess.run(["/bin/sh", "-c", command], cwd=home, timeout=5, check=True,
                       env=dict(LOG=str(self.log), PATH=f"{home}:/usr/bin:/bin", LANG="C.UTF-8"))
        argv, _ = json.loads(self.log.read_text())
        self.assertEqual(argv[1:], ["--tui", "--at", "2:4", "--", str(path)])
        self.assertFalse((home / "BAD").exists())
        self.assertEqual(path.read_text(), "first\n中文\n")

    def test_copy_location_rechecks_source_and_never_yanks_secrets(self):
        self.launch("forge")
        self.send(b":call setreg('\"','safe') | call echoraw('[ready]')\r", b"[ready]")
        for name in (".env", "id_rsa", "secret.PEM", "alias", "missing"):
            path = self.log.parent / name
            if name == "alias":
                path.symlink_to(".env")
            elif name != "missing":
                path.touch()
            self.send(f":edit {name}\r:JVideCopyLocation\r".encode(), "非敏感".encode())
        self.send(b":buffer 1\r vT", "项目根目录".encode())
        self.source.unlink()
        self.send(b"y", "非敏感".encode())
        self.send(b"\x1b:call echoraw('unchanged=' .. getreg('\"'))\r", b"unchanged=safe")
        self.quit()

    def test_background_in_each_host_and_lightweight_fallback(self):
        for host in HOSTS:
            with self.subTest(host=host):
                profile = self.jterm() if host == "aether" else {}
                self.launch(host + "-kitty", JTERM_JVIDE_BACKGROUND="light", VIMRC_SKIP_PLUGINS="0", **profile)
                self.send(b":call echoraw('bg=' .. &background .. '/' .. g:colors_name)\r", b"bg=light/spacemacs")
                self.send(b""":call echoraw('strip=' .. synIDattr(hlID('SimpleLineMid'), 'bg#', 'gui'))\r""",
                          b"strip=#f2efe9")
                self.send(b""":call echoraw('preview=' .. synIDattr(synIDtrans(hlID('SFinderPreviewLine')), 'bg#', 'gui'))\r""",
                          b"preview=#e4edf5")
                self.send(b""":call echoraw('tree=' .. synIDattr(synIDtrans(hlID('SimpleTreeDirColor')), 'fg#', 'gui'))\r""",
                          b"tree=#245fa2")
                self.send(b":SpacemacsThemeDark\r:call echoraw('manual=' .. &background)\r", b"manual=dark")
                self.send(b""":call echoraw('strip=' .. synIDattr(hlID('SimpleLineMid'), 'bg#', 'gui'))\r""",
                          b"strip=#212026")
                self.send(b""":call echoraw('preview=' .. synIDattr(synIDtrans(hlID('SFinderPreviewLine')), 'bg#', 'gui'))\r""",
                          b"preview=#343e4c")
                self.quit()
                self.doCleanups()
        self.launch("anvil", JTERM_JVIDE_BACKGROUND="light")
        self.send(b":call echoraw('fallback=' .. &background .. '/' .. g:colors_name)\r", b"fallback=light/morning")
        self.quit()

    def test_background_requires_a_direct_offer_and_respects_preferences(self):
        for before, override in [
            ("let g:vimrc_background = 'dark'", {}), ("set background=dark", {}),
            ("", {"JTERM_JVIDE_TUI": ""}), ("", {"JTERM_JVIDE_TUI": "future"}),
            ("", {"JTERM_JVIDE_BACKGROUND": "light|quit"}), ("", {"TMUX": "mux"}),
            ("", {"SSH_CONNECTION": "remote"}), ("", {"VIM_TERMINAL": "1"}),
            ("", {"TERM_PROGRAM": "unknown"}), ("", {"JTERM_JVIDE_BACKGROUND": "dark"}),
        ]:
            with self.subTest(before=before, env=override):
                self.launch("forge", before, **{"JTERM_JVIDE_BACKGROUND": "light", **override})
                self.send(b":call echoraw('bg=' .. &background .. '/' .. g:vimrc_background)\r", b"bg=dark/dark")
                self.quit()
                self.doCleanups()

    def test_refocus_uses_pane_luminance_without_stealing_edits_or_overrides(self):
        query = b"\x1b]11;?\x1b\\"
        for host in HOSTS:
            with self.subTest(host=host):
                profile = self.jterm() if host == "aether" else {}
                start = self.launch(host, colors=True, VIMRC_SKIP_PLUGINS="0",
                                    JTERM_JVIDE_BACKGROUND="dark", **profile)
                capability = self.send(b""":call echoraw('osc=' .. exists('v:termosc') .. nr2char(64) .. 'end')\r""", b"@end")
                if b"osc=1@end" not in capability:
                    self.assertNotIn(query, start)
                    self.quit()
                    self.doCleanups()
                    continue
                self.assertIn(query, start)
                self.send(b"A dirty\x1b:autocmd ColorScheme spacemacs call echoraw('[applied ' .. &background .. ']')\r"
                          b":call echoraw('[set-up]')\r", b"[set-up]")
                for report, theme in ((b"0000/ffff/0000\x1b\\", b"light"), (b"ff/00/ff\x07", b"dark")):
                    self.send(b"\x1b[O", b"[focus-out]")
                    self.assertIn(query, self.send(b"\x1b[I", b"[focus-in]"))
                    self.send(b"\x1b]11;rgb:" + report, b"[applied " + theme + b"]")
                    self.send(b":call echoraw('kept=' .. getline(1) .. &modified .. '/' .. g:vimrc_background)\r",
                              b"kept=initial dirty1/" + theme)
                self.send(b":SpacemacsThemeLight\r", b"[applied light]")
                self.send(b"\x1b[O", b"[focus-out]")
                self.assertNotIn(query, self.send(b"\x1b[I", b"[focus-in]"))
                # No focus switch or restart is needed to rejoin a pane.
                self.send(b":JVideFollowTheme\r", query)
                self.send(b"\x1b]11;rgb:0000/0000/0000\x07", b"[applied dark]")
                self.send(b":call echoraw('resumed=' .. getline(1) .. &modified)\r", b"resumed=initial dirty1")
                self.quit()
                self.doCleanups()

    def test_late_override_and_explicit_current_theme_stop_following(self):
        query = b"\x1b]11;?\x1b\\"
        for command in (b"set t_RB=", b"SpacemacsThemeDark", b"set background=dark", b"unlet g:vimrc_background"):
            with self.subTest(command=command):
                start = self.launch("forge", colors=True, VIMRC_SKIP_PLUGINS="0",
                                    JTERM_JVIDE_BACKGROUND="dark")
                if query in start:
                    self.send(b":JVideReload\r:call echoraw('[reloaded]')\r", b"[reloaded]")
                    self.send(b"\x1b[O", b"[focus-out]")
                    self.assertIn(query, self.send(b"\x1b[I", b"[focus-in]"))
                self.send(b":" + command + b"\r:call echoraw('[pinned]')\r", b"[pinned]")
                self.send(b"\x1b[O", b"[focus-out]")
                self.assertNotIn(query, self.send(b"\x1b[I", b"[focus-in]"))
                self.quit()
                self.doCleanups()

    def test_disabling_live_theme_queries_keeps_the_host_picker_available(self):
        startup = self.launch("ember", colors=True, JTERM_JVIDE_BACKGROUND="light", VIMRC_SKIP_PLUGINS="0")
        actions = (b":let ids = map(VimrcWorkbenchActions(), 'v:val.id') | "
                   b"call echoraw('available=' .. (index(ids,'simple_host_shell') >= 0) .. "
                   b"(index(ids,'simple_host_theme') >= 0) .. '!')\r")
        self.send(actions, b"available=11!" if b"\x1b]11;?\x1b\\" in startup else b"available=10!")
        self.send(b":let g:jvide_terminal_theme = 0\r" + actions, b"available=10!")
        self.send(b":let g:jvide_terminal_theme = 1 | set t_RB=\r" + actions, b"available=10!")
        self.quit()
        self.doCleanups()

        self.launch("ember", colors=True, JTERM_JVIDE_BACKGROUND="light", VIMRC_SKIP_PLUGINS="0",
                    local="command! JVideFollowTheme call echoraw('[personal-theme]')")
        self.send(actions, b"available=10!")
        self.send(b":JVideFollowTheme\r", b"[personal-theme]")
        self.quit()

    def test_personal_or_nested_background_never_requests_a_focus_report(self):
        for before, extra in [
                ("let g:vimrc_background = 'light'", {}), ("set background=light", {}),
                ("", {"local": "set background=light"}),
                ("let g:spacemacs_theme_mode = 'light'", {}), ("let g:jvide_terminal_theme = 0", {}),
                ("set t_RB=", {}), ("", {"SSH_CONNECTION": "remote"}), ("", {"TMUX": "nested"})]:
            with self.subTest(before=before, extra=extra):
                self.launch("forge", before, colors=True, JTERM_JVIDE_BACKGROUND="light",
                            VIMRC_SKIP_PLUGINS="0", **extra)
                self.send(b"\x1b[O", b"[focus-out]")
                self.assertNotIn(b"\x1b]11;?", self.send(b"\x1b[I", b"[focus-in]"))
                self.quit()
                self.doCleanups()

    def test_choose_an_embedded_file_shell_without_changing_the_source(self):
        self.launch("anvil", "let g:simpleterminal_shell = '/bin/sh'", VIMRC_SKIP_PLUGINS="0",
                    JTERM_JVIDE_BACKGROUND="dark")
        # Vim resizes its inner PTY on a later redraw. Sample its actual
        # width until it catches up, even on a busy software renderer.
        self.send(b":let g:probe = timer_start(100, {_-> mode() ==# 't' ? echoraw('width=' .. "
                  b"&columns .. '/' .. term_getsize(bufnr())[1] .. '/' .. v:errmsg .. '!') : 0}, {'repeat': -1})\r"
                  b"A dirty\x1b vT", "项目根目录".encode())
        self.send(b"\t", "文件目录".encode())
        self.send(b"s", "F8 隐藏".encode())
        result = self.log.parent / "where"
        self.send(b'inside_pid=$$; echo "$JTERM_JVIDE_TUI:$JTERM_JVIDE_BACKGROUND:$JTERM_VIM9_AUTO_GUI" > ~/env; '
                  b'pwd > ~/where; echo READY-EMBEDDED\r', b"READY-EMBEDDED")
        until = time.monotonic() + 8
        while time.monotonic() < until and not (result.exists() and result.read_text()):
            time.sleep(.03)
        self.assertEqual(result.read_text().strip(), str(self.source.parent))
        self.assertEqual((self.log.parent / "env").read_text().strip(), "::0")
        for width in (48, 105):
            fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, width, 0, 0))
            os.kill(self.proc.pid, signal.SIGWINCH)
            # A synthetic SIGWINCH during the probe callback can stay
            # pending until the next input. Wake the empty shell line
            # with Ctrl-U and require both outer and inner sizes.
            self.send(b"\x15", f"width={width}/{int(width * .82)}/!".encode())
        self.send(b"\x1b[19~:call timer_stop(g:probe) | call echoraw('source=' .. getline(1) .. &modified .. (getcwd() ==# $HOME))\r",
                  b"source=initial dirty11")
        self.send(b"\x1b[19~", "F8 隐藏".encode())
        self.send(b'test "$inside_pid" = "$$" && echo RESTORED-\'SHELL\'\r', b"RESTORED-SHELL")
        self.send(b"\x1b[19~:call echoraw('back=' .. getline(1) .. &modified)\r", b"back=initial dirty1")
        self.send(b":SimpleTerminalKill\r:call echoraw('[killed=' .. v:errmsg .. ']')\r", b"[killed=]")
        self.quit()
        self.assertFalse(self.log.exists())
        self.assertEqual(self.source.read_text(), "initial\n")

    def test_hidden_shell_returns_on_release_and_clean_exit_restores_editor(self):
        local = r"""
function! SampleTerminal(timer) abort
  if mode() ==# 't'
    call echoraw('[job ' .. bufnr() .. ']')
  elseif mode() ==# 'n' && win_gettype() ==# '' && exists('*simpleterminal#HiddenLocal')
    let cells = map(range(1, &columns), {_,c -> screenstring(1,c)})
    let col = index(cells, '继') + 1
    call echoraw(printf('[source %d %d %d %d %d %s]', bufnr(), has('statusline_click'),
          \ simpleterminal#HiddenLocal(), col, &modified, v:errmsg))
  endif
endfunction
autocmd VimEnter * call timer_start(80, function('SampleTerminal'), {'repeat': -1})
"""
        self.launch("ember", "let g:simpleterminal_shell = '/bin/sh'", local=local,
                    VIMRC_SKIP_PLUGINS="0", JTERM_JVIDE_BACKGROUND="dark")
        self.send(b"A dirty\x1b vTs", b"[job ")
        self.send(b"parent=$$\r", b"[job ")
        sample = self.send(b"\x1b[19~", b" 1 ]")
        match = re.search(rb"\[source (\d+) ([01]) (\d+) (\d+) 1 \]", sample)
        self.assertIsNotNone(match, sample[-200:])
        source, clickable, buf, col = map(int, match.groups())
        self.assertGreater(buf, 0)
        self.assertGreater(col, 0)
        hidden = match[0]
        if clickable:
            # Move off the original cell to cancel. Use a different
            # press position so the next gesture is not a double-click.
            self.send(f"\x1b[<0;{col + 2};1M".encode(), hidden)
            self.send(f"\x1b[<0;{col + 3};1m".encode(), hidden)
            self.send(f"\x1b[<0;{col};1M".encode(), hidden)
            restore = f"\x1b[<0;{col};1m".encode()
        else:
            restore = b"\x1b[19~"
        self.send(restore, f"[job {buf}]".encode())
        self.send(b'test "$parent" = "$$" && echo same-\'job\'\r', b"same-job")
        self.send(b"exit 0\r", f"[source {source} {clickable} 0 0 1 ]".encode())
        self.send(b":call echoraw('kept=' .. getline(1))\r", b"kept=initial dirty")
        self.quit()

    def test_session_counter_click_resumes_only_the_selected_shell(self):
        local = r"""
function! SessionBar(timer) abort
  if mode() ==# 't'
    call echoraw('[active ' .. bufnr() .. ']')
  elseif &buftype ==# 'nofile' && getline(4) =~# '@review'
    call echoraw('[choosing]')
  elseif mode() ==# 'n' && exists('*simpleterminal#HiddenLocals')
    let cells = map(range(1, &columns), {_,c -> screenstring(1,c)})
    let column = index(cells, '会') + 1
    call echoraw(printf('[sessions %d %d %d %s]', len(simpleterminal#HiddenLocals()),
          \ has('statusline_click'), column, v:errmsg))
  endif
endfunction
autocmd VimEnter * call timer_start(80, function('SessionBar'), {'repeat': -1})
"""
        self.launch("forge", "let g:simpleterminal_shell = '/bin/sh'", local=local,
                    VIMRC_SKIP_PLUGINS="0", JTERM_JVIDE_BACKGROUND="dark")
        self.send(b" vTs", b"[active ")
        self.send(b"original=$$; echo project-'ready'\r", b"project-ready")
        self.send(b"\x1b[19~", b"[sessions 1 ")
        self.send(b" vTs", b"[active ")
        self.send(b"echo review-'ready'\r", b"review-ready")
        self.send(b"\x1b[19~:SimpleTerminalAlias @review\r", b"[sessions 2 ")
        sample = self.send(b"", b" ]")
        match = re.search(rb"\[sessions 2 ([01]) ([1-9]\d*) \]", sample)
        self.assertIsNotNone(match, sample[-250:])
        clickable, col = map(int, match.groups())
        if clickable:
            self.send(f"\x1b[<0;{col};1M".encode(), match[0])
            self.send(f"\x1b[<0;{col};1m".encode(), b"[choosing]")
        else:
            self.send(b" vTh", b"[choosing]")
        self.send(b"\x0e\r", b"[active ")
        self.send(b'test "$original" = "$$" && echo project-\'restored\'\r', b"project-restored")
        self.send(b"exit 0\r", b"[sessions 1 ")
        # The dead current job must not redirect Kill to its neighbour.
        self.send(b":SimpleTerminalLocal @review\r", b"[choosing]")
        self.send(b"\r", b"[active ")
        self.send(b"exit 0\r", b"[sessions 0 ")
        self.quit()

    def test_unsuccessful_embedded_shell_exit_keeps_output_until_f8(self):
        local = r"""
function! SampleExit(timer) abort
  if &columns != 48
    return
  endif
  let terms = filter(popup_list(), {_,id -> getwinvar(id, '&buftype') ==# 'terminal'})
  if !empty(terms)
    call echoraw('resized=' .. trim(popup_getoptions(terms[0]).title))
  elseif mode() ==# 'n' && win_gettype() ==# ''
    call echoraw('editor=' .. getline(1) .. '/' .. v:errmsg .. '!')
  endif
endfunction
autocmd VimEnter * call timer_start(80, function('SampleExit'), {'repeat': -1})
"""
        self.launch("frost", "let g:simpleterminal_shell = '/bin/sh'", local=local, VIMRC_SKIP_PLUGINS="0")
        self.send(b" vTs", "F8 隐藏".encode())
        self.send(b"echo check-failure; exit 7\r", "退出码 7".encode())
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 48, 0, 0))
        os.kill(self.proc.pid, signal.SIGWINCH)
        self.send(b"", "resized=退出码 7  F8 返回".encode())
        self.send(b"\x1b[19~", b"editor=initial/!")
        self.quit()

    def test_focus_return_refreshes_clean_files_and_keeps_unsaved_text(self):
        for name in HOSTS:
            with self.subTest(host=name):
                profile = {}
                if name == "aether":
                    profile = self.jterm()
                startup = self.launch(name, **profile)
                self.assertIn(FOCUS_ON, startup)
                self.send(b"\x1b[O", b"[focus-out]")
                self.source.write_text("external change\n")
                self.send(b"\x1b[I", b"[focus-in]")
                self.send(b":call echoraw('read=' .. getline(1))\r", b"read=external change")
                self.send(b"A local\x1b\x1b[O", b"[focus-out]")
                self.source.write_text("second change on disk\n")
                self.send(b"\x1b[I", b"[focus-in]")
                self.send(b":call echoraw('keep=' .. getline(1) .. &modified)\r", b"keep=external change local1")
                self.assertIn(FOCUS_OFF, self.quit())
                self.doCleanups()

    def jterm(self):
        profile = Path(os.environ.get("JTERM_CORE_ROOT", ROOT.parent / "jterm_core"))
        entry = profile / "crates/jterm_runtime/terminfo/jterm-256color.bin"
        if not entry.is_file():
            self.skipTest("Set JTERM_CORE_ROOT for the hosted terminfo entry")
        return dict(TERM="jterm-256color", TERMINFO="hex:" + entry.read_bytes().hex())

    def test_focus_offer_is_local_and_respects_personal_settings(self):
        profile = self.jterm()
        for before, env in [
            ("", {"JTERM_JVIDE_TUI": ""}), ("", {"SSH_TTY": "/dev/pts/1"}),
            ("", {"TMUX": "mux"}), ("let g:jvide_terminal_focus = 0", {}),
            ("set t_fe=custom", {}), ("set t_fe= t_fd=", {}), ("set noesckeys", {}),
        ]:
            with self.subTest(before=before, env=env):
                self.assertNotIn(FOCUS_ON, self.launch("aether", before, **profile, **env))
                self.assertNotIn(FOCUS_OFF, self.quit())
                self.doCleanups()


if __name__ == "__main__":
    unittest.main()
