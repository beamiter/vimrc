" A finite marked set combines disk files with live unsaved buffers.
set nocompatible hidden nomore noswapfile encoding=utf-8
let s:repo = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:repo)
let g:simpletree_daemon_path = s:repo .. '/tests/fake_tree_daemon.py'
let g:simpletree_git_status = 0
let g:simpletree_persist_width = 0
let g:simpletree_state_file = tempname()
let g:simpletree_bookmarks_file = tempname()
let s:root = tempname()
call mkdir(s:root)
let s:live = s:root .. '/a 漢字.txt'
let s:disk = s:root .. '/b [#]$HOME.txt'
let s:binary = s:root .. '/c.bin'
let s:extra = s:root .. '/d.txt'
let s:outside = tempname()
call writefile(['disk version'], s:live)
call writefile(['other', "中文 match.+\r"], s:disk)
call writefile(["match.+\nignored"], s:binary)
call writefile(['match.+ unmarked'], s:extra)
call writefile(['match.+ outside'], s:outside)
runtime plugin/simpletree.vim
if $SIMPLETREE_TEST_FINDER ==# '1'
  execute 'set runtimepath^=' .. fnameescape(s:repo .. '/../simplefinder')
  runtime plugin/simplefinder.vim
endif
try
  execute 'edit ' .. fnameescape(s:live)
  let s:buf = bufnr()
  call setline(1, '😀match.+ match.+')
  enew
  execute 'SimpleTree ' .. fnameescape(s:root)
  call setqflist([], ' ', {'title': 'fixture', 'items': map(
        \ [s:disk, s:live, s:binary], {_, p -> {'filename': p, 'lnum': 1}})})
  SimpleTreeMarkQuickfix
  let s:marks = simpletree#ExternalMarkedPaths()
  call assert_equal(3, len(s:marks))
  let @/ = 'keep this'
  let s:owner = win_getid()
  let s:events = 0
  autocmd User SimpleResultsChanged let s:events += 1
  SimpleTreeGrepMarked! match.+
  let s:matches = getqflist()
  call assert_equal(1, s:events)
  call assert_equal(2, len(s:matches))
  call assert_equal([s:buf, 1, 5, 12], [s:matches[0].bufnr, s:matches[0].lnum,
        \ s:matches[0].col, s:matches[0].end_col])
  if has('patch-9.0.1688')
    call assert_equal({'vimrc_grep': v:true, 'line': '😀match.+ match.+', 'matches': [[4, 11], [12, 19]]},
          \ s:matches[0].user_data)
    call assert_equal({'vimrc_grep': v:true, 'line': '中文 match.+', 'matches': [[7, 14]]},
          \ s:matches[1].user_data)
  endif
  call assert_equal(s:disk, fnamemodify(bufname(s:matches[1].bufnr), ':p'))
  call assert_equal([2, 8], [s:matches[1].lnum, s:matches[1].col])
  call assert_false(bufloaded(s:matches[1].bufnr))
  call assert_equal('keep this', @/)
  call assert_equal(s:owner, win_getid())
  call assert_equal(['disk version'], readfile(s:live))
  call assert_true(getbufvar(s:buf, '&modified'))
  let s:meta = getqflist({'id': 0, 'changedtick': 0})
  SimpleTreeGrepMarked disk version
  SimpleTreeGrepMarked \(
  call assert_equal(s:meta, getqflist({'id': 0, 'changedtick': 0}))
  call writefile(repeat(['match'], 2001), s:disk)
  SimpleTreeGrepMarked match
  call assert_equal(s:meta, getqflist({'id': 0, 'changedtick': 0}))
  call assert_equal(1, s:events)
  call delete(s:disk)
  if has('unix') && executable('ln')
    call system('ln -s ' .. shellescape(s:outside) .. ' ' .. shellescape(s:disk))
  endif
  SimpleTreeGrepMarked ^😀\zsmatch
  call assert_equal(1, len(getqflist()))
  call assert_equal(5, getqflist()[0].col)
  SimpleTreeGrepMarked match
  call assert_equal([s:buf], map(getqflist(), 'v:val.bufnr'))
  if has('patch-9.0.1688')
    call assert_equal([[4, 9], [12, 17]], getqflist()[0].user_data.matches)
  endif
  call assert_equal(s:marks, simpletree#ExternalMarkedPaths())
  if $SIMPLETREE_TEST_FINDER ==# '1'
    SimpleFinderQuickfix match
    call feedkeys("\<C-l>", 'xt')
    lclose
    call assert_equal(getqflist(), getloclist(s:owner))
    if has('patch-9.0.1688') && isdirectory(s:repo .. '/../simplemulti')
      execute 'set runtimepath^=' .. fnameescape(s:repo .. '/../simplemulti')
      runtime plugin/simplemulti.vim
      if exists(':SimpleMultiFromQuickfix') == 2
        let s:loc = getloclist(s:owner)
        execute 'sbuffer ' .. s:buf
        call setloclist(0, s:loc)
        SimpleMultiFromQuickfix!
        call assert_equal(['match', 'match'], simplemulti#SelectionTexts())
        SimpleMultiClear
        close
      endif
    endif
  endif
  if has('patch-9.0.1688')
    call setbufline(s:buf, 1, ['aaa', repeat('a', 257), repeat('a', 4097)])
    SimpleTreeGrepMarked ^a
    call assert_equal([[0, 1]], getqflist()[0].user_data.matches)
    call assert_true(getqflist()[2].user_data.truncated)
    SimpleTreeGrepMarked! a
    call assert_equal([[0, 1], [1, 2], [2, 3]], getqflist()[0].user_data.matches)
    call assert_true(getqflist()[1].user_data.truncated)
    SimpleTreeGrepMarked $
    call assert_true(getqflist()[0].user_data.truncated)
  endif
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call simpletree#Stop()
  call delete(s:root, 'rf')
  call delete(s:outside)
  call delete(g:simpletree_state_file)
  call delete(g:simpletree_bookmarks_file)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
