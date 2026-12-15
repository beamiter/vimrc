" Test the source actions with the real parser, including cold-cache replies.
set nocompatible encoding=utf-8 hidden nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:release = s:root .. '/target/release/simplemarkdown-daemon'
let g:simplemarkdown_daemon_path = executable(s:release) ? s:release : s:root .. '/target/debug/simplemarkdown-daemon'
let g:simplemarkdown_auto_open = 0
runtime plugin/simplemarkdown.vim
let s:tmp = tempname()
call mkdir(s:tmp .. '/autoload', 'p')
let g:copies = []
function! s:Wait() abort
  for i in range(500)
    if simplemarkdown#core#PendingCount() == 0 | return | endif
    sleep 10m
  endfor
  throw 'timed out waiting for parser'
endfunction
function! s:Selected(first, last) abort
  call assert_equal('V', mode(1), 'selection is linewise')
  call assert_equal([a:first, a:last], [line('v'), line('.')])
  execute "normal! \<Esc>"
endfunction
try
  enew
  setlocal filetype=markdown
  let s:lines = ['Preface', '', '总览', '====', '', '## One', 'body', '',
        \ '~~~~md', '## code', '~~~', '# still code', '~~~~', '',
        \ '#### Deep', 'text', '', 'Two', '---', '', '## Three', 'end',
        \ '# New root', '', '## Four', 'tail']
  call setline(1, s:lines)
  let &l:undolevels = &l:undolevels
  call setreg('"', 'safe')
  call cursor(12, 1)
  SimpleMarkdownSelectSection
  call s:Wait()
  call s:Selected(6, 17)
  call cursor(16, 1)
  call assert_match('总览 › One › Deep', execute('SimpleMarkdownSectionPath'))
  call assert_match('SimpleClipboard', execute('SimpleMarkdownCopySection'))
  call writefile(['function! simpleclipboard#CopyToSystemClipboard(text) abort',
        \ '  call add(g:copies, a:text)', '  return v:true', 'endfunction'],
        \ s:tmp .. '/autoload/simpleclipboard.vim')
  execute 'source ' .. fnameescape(s:tmp .. '/autoload/simpleclipboard.vim')
  SimpleMarkdownSectionPath!
  2SimpleMarkdownCopySection
  call assert_equal(['总览 › One › Deep', join(s:lines[5:16], "\n")], g:copies)
  call assert_equal(16, line('.'))
  2SimpleMarkdownSelectSection
  call s:Selected(6, 17)
  call cursor(6, 1)
  2SimpleMarkdownNextSection
  call assert_equal(21, line('.'), 'skip descendants and count siblings')
  SimpleMarkdownNextSection
  call assert_equal(21, line('.'), 'stay inside parent')
  SimpleMarkdownPrevSection
  call assert_equal(18, line('.'), 'Setext heading starts above its underline')
  call feedkeys("\<Plug>(simplemarkdown-prev-section)", 'xt')
  call assert_equal(6, line('.'))
  call cursor(1, 1)
  SimpleMarkdownCopySection
  call assert_equal(2, len(g:copies), 'preamble has no section')
  call cursor(26, 1)
  setlocal readonly
  SimpleMarkdownCopySection
  call assert_equal("## Four\ntail", g:copies[-1])
  setlocal noreadonly
  call assert_equal('safe', getreg('"'))
  call assert_equal(s:lines, getline(1, '$'))
  call setline(26, 'fresh')
  SimpleMarkdownCopySection
  call cursor(25, 1)
  call s:Wait()
  call assert_equal(3, len(g:copies), 'moved cursor discards stale copy')
  call setline(26, 'changed')
  SimpleMarkdownCopySection
  new
  close
  call s:Wait()
  call assert_equal(3, len(g:copies), 'switching windows cancels copy')
  call setline(26, 'another edit')
  SimpleMarkdownSelectSection
  call setline(26, 'new revision')
  call s:Wait()
  call assert_equal('n', mode(1), 'late selection discarded')
  let &l:undolevels = &l:undolevels
  call cursor(26, 1)
  SimpleMarkdownSelectSection
  call s:Wait()
  call assert_equal('V', mode(1))
  normal! d
  call assert_equal(24, line('$'))
  undo
  call assert_equal('new revision', getline(26), 'native undo restores exactly the selected section')
catch
  call assert_report(v:exception .. ' at ' .. v:throwpoint)
finally
  call simplemarkdown#Stop()
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
