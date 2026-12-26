" Capture OSC52 in a private file. Neither a shell nor an external base64
" command should be needed, including on early Vim 9.1.
set nocompatible encoding=utf-8 nomore nomagic
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:tmp = tempname()
call mkdir(s:tmp, 'p', 0700)
let $PATH = s:tmp
let &shell = s:tmp .. '/no-shell'
let $TMUX = ''
let $STY = ''
let $TERM = 'xterm'
let g:simpleclipboard_daemon_enabled = 0
let g:simpleclipboard_daemon_autostart = 0
let g:simpleclipboard_osc52_tty = s:tmp .. '/output'
runtime plugin/simpleclipboard.vim

function! s:Check(value, encoded) abort
  call assert_true(simpleclipboard#CopyText(a:value))
  let result = simpleclipboard#LastCopy()
  call assert_equal(['OSC52', 'success', strlen(a:value)], [result.method, result.outcome, result.bytes])
  call assert_equal(["\x1b]52;c;" .. a:encoded .. "\x07"], readfile(g:simpleclipboard_osc52_tty, 'b'))
endfunction

try
  call assert_false(executable('base64'))
  call assert_match('OSC52: enabled', execute('SimpleCopyStatus'))
  call s:Check('', '')
  call s:Check('a', 'YQ==')
  call s:Check('ab', 'YWI=')
  call s:Check('abc', 'YWJj')
  call s:Check("\n中😀\n\n", 'CuS4rfCfmIAKCg==')
  call s:Check("a\r\nb\r\nc\n", 'YQ0KYg0KYwo=')
  call s:Check("\x80\x90\x9f\xbf\xff", 'gJCfv/8=')

  " The 15-byte unit straddles legacy encoder blocks inside a UTF-8 character.
  let s:unit = "ab中😀fg\r\nx?"
  let s:encoded = 'YWLkuK3wn5iAZmcNCng/'
  call s:Check(repeat(s:unit, 5000), repeat(s:encoded, 5000))
  let s:before = readfile(g:simpleclipboard_osc52_tty, 'b')
  call assert_false(simpleclipboard#CopyText(repeat(s:unit, 5000) .. 'a'))
  call assert_match('OSC52 refused 75001 bytes', simpleclipboard#LastCopy().error)
  call assert_equal(s:before, readfile(g:simpleclipboard_osc52_tty, 'b'))
  let g:simpleclipboard_osc52_limit = 90001
  call s:Check(repeat(s:unit, 6000) .. 'a', repeat(s:encoded, 6000) .. 'YQ==')

  let g:simpleclipboard_osc52_limit = 5
  let g:simpleclipboard_osc52_truncate = 1
  call s:Check("a中😀\n", 'YeS4rQ==')
  call assert_equal("a中😀\n", getreg('"'))
  let s:before = readfile(g:simpleclipboard_osc52_tty, 'b')
  let g:simpleclipboard_osc52_limit = 0
  call assert_false(simpleclipboard#CopyText('x'))
  call assert_match('OSC52: blocked (invalid limit)', execute('SimpleCopyStatus'))
  let g:simpleclipboard_osc52_limit = 75000
  let g:simpleclipboard_disable_osc52 = 1
  call assert_false(simpleclipboard#CopyText('x'))
  call assert_match('OSC52: disabled', execute('SimpleCopyStatus'))
  call assert_equal(s:before, readfile(g:simpleclipboard_osc52_tty, 'b'))
finally
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
