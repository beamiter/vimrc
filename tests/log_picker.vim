set nocompatible encoding=utf-8 hidden nomore lines=42 columns=142
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:real = $SIMPLEPREVIEW_TEST_FINDER ==# '1'
let s:tmp = tempname()
let g:simplefinder_panel_width = 38
let g:simplefinder_preview = 1
call mkdir(s:tmp .. '/autoload', 'p')
call writefile(['{}'], s:tmp .. '/package.json')
runtime plugin/simplepreview.vim
call assert_match('SimpleFinder', execute('SimplePreviewFindLog'))
call assert_match('SimpleClipboard', execute('SimplePreviewCopyLog'))
let g:copied = []
call writefile(['function! simpleclipboard#CopyToSystemClipboard(text) abort',
      \ '  call add(g:copied, a:text)', '  return v:true', 'endfunction'], s:tmp .. '/autoload/simpleclipboard.vim')
execute 'source ' .. fnameescape(s:tmp .. '/autoload/simpleclipboard.vim')
if s:real
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
  runtime plugin/simplefinder.vim
else
  call writefile(['function! simplefinder#Pick(spec) abort',
        \ '  let g:received = deepcopy(a:spec)', 'endfunction'], s:tmp .. '/autoload/simplefinder.vim')
  execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplefinder.vim')
endif
function! s:Choose() abort
  if s:real
    call feedkeys("\<CR>", 'xt')
  else
    call g:received.Accept(g:received.items[0], 'edit')
  endif
endfunction
function! s:Wait(condition) abort
  for l:n in range(500)
    if eval(a:condition) | return | endif
    sleep 10m
  endfor
  throw 'timed out: ' .. a:condition
endfunction
try
  call assert_match('no output', execute('SimplePreviewFindLog'))
  call assert_match('no matching', execute('SimplePreviewCopyLog'))
  call assert_equal('idle', simplepreview#Status().state)
  let s:program = join(['import time,os', 'print("context")', 'print("repeated")',
        \ 'print("\x1b[31mrepeated\x1b[0m",flush=True)',
        \ 'while not os.path.exists("go"): time.sleep(.01)',
        \ 'for n in range(198): print("tail-%d" % n)'], "\n")
  call writefile(split(s:program, "\n"), s:tmp .. '/fixture.py')
  call simplepreview#Start(['python3', 'fixture.py'], s:tmp)
  call s:Wait('simplepreview#Status().last_line ==# "repeated"')
  SimplePreviewCopyLog .*
  call assert_equal([], g:copied, 'filter is literal and an empty match preserves the clipboard')
  SimplePreviewCopyLog repeated
  SimplePreviewCopyLog
  call assert_equal(["repeated\nrepeated", "context\nrepeated\nrepeated"], g:copied)
  call assert_equal(1, winnr('$'))
  SimplePreviewFindLog repeated
  if s:real
    call assert_match('3  repeated', getline(4))
    call assert_match('2  repeated', getline(5))
    let s:preview = join(getbufline(winbufnr(popup_list()[0]), 1, '$'))
    call assert_match('context.*> 3  repeated', s:preview)
  else
    call assert_equal('repeated', g:received.query)
    call assert_equal([3, 2, 1], map(copy(g:received.items), {_, v -> v.sequence}))
    call assert_notmatch("\x1b", string(g:received.items))
  endif
  call writefile(['continue'], s:tmp .. '/go')
  call s:Wait('simplepreview#Status().last_line ==# "tail-197" && simplepreview#Status().state ==# "exited"')
  call s:Choose()
  call assert_equal(200, line('$'))
  call assert_equal(2, line('.'), 'one line rotated out, newest duplicate is now second')
  call assert_equal('repeated', getline('.'))
  call assert_false(&modifiable)
  SimplePreviewCopyLog
  call assert_equal(200, len(split(g:copied[-1], "\n")))
  call assert_notmatch('context', g:copied[-1], 'dropped lines stay out of the copy')
  close
  let s:origin = win_getid()
  SimplePreviewFindLog tail
  call simplepreview#Start(['python3', '-c', 'print("tail-197")'], s:tmp)
  call s:Wait('simplepreview#Status().state ==# "exited"')
  call s:Choose()
  call assert_equal(s:origin, win_getid(), 'stale job cannot open another job''s output')
  call assert_equal(1, winnr('$'))
finally
  call simplepreview#Stop()
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
