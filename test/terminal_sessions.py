#!/usr/bin/env python3
"""Exercise multiple hidden shells in real Vim, Finder and child PTYs."""
import unittest

import terminal_host


HIDE = b"\x1b[19~"
PROBE = r"""
function! SessionProbe(timer) abort
  if mode() ==# 't'
    call echoraw('[shell ' .. bufnr() .. ']')
    " Vim may redraw the command in separate runs with cursor moves
    " between them. Inspect the child terminal row before hiding it.
    if term_getline(bufnr(), '.') =~# 'echo saved-\s*$'
      call echoraw('[pending-input]')
    endif
  elseif mode() ==# 'n' && &buftype ==# '' && exists('*simpleterminal#HiddenLocals')
    let rows = simpleterminal#HiddenLocals()
    let names = map(rows, {_, r -> r.alias})
    call echoraw(printf('[source:%s:%d:%d:%s]', join(names, ','), &modified, getcwd() ==# $HOME, v:errmsg))
  elseif &buftype ==# 'nofile' && getline(4) =~# '@'
    call echoraw('[picker:' .. matchstr(getline(4), '@\w\+') .. ']')
  endif
endfunction
autocmd VimEnter * call timer_start(80, function('SessionProbe'), {'repeat': -1})
"""


class Sessions(unittest.TestCase):
    launch = terminal_host.Host.launch
    send = terminal_host.Host.send
    quit = terminal_host.Host.quit

    def setUp(self):
        self.launch("frost", "let g:simpleterminal_shell = '/bin/sh'", local=PROBE,
                    VIMRC_SKIP_PLUGINS="0", JTERM_JVIDE_BACKGROUND="dark")
        self.send(b":setlocal number relativenumber signcolumn=yes\rA dirty\x1b vTs", b"[shell ")
        self.send(b"root=$$; echo root-'ready'\r", b"root-ready")
        self.send(b"echo saved-", b"[pending-input]")
        self.send(HIDE + b":SimpleTerminalAlias @root\r", b"[source:@root:1:1:]")
        self.send(b" vT\ts", b"[shell ")
        self.send(b"file=$$; echo file-'ready'\r", b"file-ready")
        self.send(HIDE + b":SimpleTerminalAlias @file\r", b"[source:@file,@root:1:1:]")
        self.send(b":call echoraw('gutter=' .. &l:number .. &l:relativenumber .. &l:signcolumn)\r",
                  b"gutter=11yes")

    def test_session_picker_requires_a_regular_editing_window(self):
        for option, enabled in (("diff", 0), ("nodiff", 1), ("previewwindow", 0), ("nopreviewwindow", 1)):
            self.send(f":setlocal {option} | call echoraw('available=' .. !!VimrcHasLocalSessions())\r".encode(),
                      f"available={enabled}".encode())
        self.send(b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_query_restore_and_exit(self):
        self.send(b" vTh", b"[picker:@file]")
        self.send(b"\x0e\r", b"[shell ")  # Ctrl-N selects the older row.
        self.send(b"'input'\r", b"saved-input")  # The unfinished line survived.
        self.send(b'test "$root" = "$$" && pwd > ~/where && echo resumed-\'root\'\r', b"resumed-root")
        self.assertEqual((self.log.parent / "where").read_text().strip(), str(self.project))
        self.send(HIDE, b"[source:@root,@file:1:1:]")
        self.send(b":SimpleTerminalLocal @file\r", b"[picker:@file]")
        self.send(b"\r", b"[shell ")
        self.send(b'test "$file" = "$$" && pwd > ~/where && echo resumed-\'file\'\r', b"resumed-file")
        self.assertEqual((self.log.parent / "where").read_text().strip(), str(self.source.parent))
        self.send(b"exit 0\r", b"[source:@root:1:1:]")
        self.send(b":SimpleTerminalLocal\r", b"[picker:@root]")
        self.send(b"\r", b"[shell ")
        self.send(b"exit 0\r", b"[source::1:1:]")
        self.send(b":call echoraw('kept=' .. getline(1))\r", b"kept=initial dirty")
        self.quit()
        self.assertFalse(self.log.exists())
        self.assertFalse((self.log.parent / "BAD").exists())
        self.assertEqual(self.source.read_text(), "initial\n")

    def test_cancel_and_stale_result(self):
        self.send(b":SimpleTerminalLocal @root\r", b"[picker:@root]")
        self.send(b"\x1b", b"[source:@file,@root:1:1:]")
        self.send(b":SimpleTerminalAlias @renamed\r:SimpleFinderResume\r", b"[picker:@root]")
        self.send(b"\x1b", b"[source:@renamed,@root:1:1:]")
        self.send(b":SimpleTerminalLocal @renamed\r", b"[picker:@renamed]")
        self.send(b"\x1b", b"[source:@renamed,@root:1:1:]")
        self.send(b":SimpleTerminalKill\r:SimpleFinderResume\r", b"[picker:@renamed]")
        self.send(b"\r", b"[source:@root:1:1:]")
        self.send(b":SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_interrupt_in_a_narrow_split_returns_to_its_source(self):
        self.send(b":let g:simplefinder_panel_width = 24 | let g:simplefinder_preview = 0\r"
                  b":vsplit | vertical resize 16 | let g:source = [win_getid(), winwidth(0)]\r vTh",
                  b"[picker:@file]")
        self.send(b"\r", b"[shell ")
        # Wait for the foreground child, then the shell prompt. The PTY
        # echoes ^C before the shell has reclaimed its input queue.
        self.send(b"PS1=file-'prompt>'\r", b"file-prompt>")
        self.send(b"sh -c \"echo cat-'ready'; exec cat\"\r", b"cat-ready")
        self.send(b"\x03", b"file-prompt>")
        self.send(b'test "$file" = "$$" && echo stopped-\'cat\'\r', b"stopped-cat")
        self.send(HIDE, b"[source:@file,@root:1:1:]")
        self.send(b":call echoraw('split=' .. ([win_getid(), winwidth(0)] == g:source) .. winnr('$'))\r",
                  b"split=12")
        self.send(b":SimpleTerminalLocal @root\r", b"[picker:@root]")
        self.send(b"\r", b"[shell ")
        self.send(b"'input'\r", b"saved-input")
        self.send(b"exit 0\r", b"[source:@file:1:1:]")
        self.send(b":SimpleTerminalLocal @file\r", b"[picker:@file]")
        self.send(b"\r", b"[shell ")
        self.send(b"exit 0\r", b"[source::1:1:]")
        self.quit()


if __name__ == "__main__":
    unittest.main()
