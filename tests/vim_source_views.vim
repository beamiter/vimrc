" Source changes remember destinations, not ranks or stale result objects.
set nocompatible encoding=utf-8 nomore noswapfile nohidden columns=145 lines=30
scriptencoding utf-8
let s:repo = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:repo)
let g:simplefinder_daemon_path = s:repo .. '/target/debug/simplefinder-daemon'
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = 50
runtime plugin/simplefinder.vim

function! s:Wait(count) abort
  for l:i in range(300)
    if getline(1) =~# 'Files .*' .. a:count .. ' results'
      return
    endif
    sleep 10m
  endfor
  call assert_report('expected Files ' .. a:count .. ', got ' .. getline(1))
endfunction

function! s:Focus() abort
  call assert_match('^▸', getline('.'))
  return [line('.'), matchstr(getline('.'), '入口\d\+\.txt')]
endfunction

function! s:Scroll(n) abort
  call feedkeys(repeat("\<Down>", winheight(0) + a:n) .. repeat("\<Up>", a:n), 'xt')
  call assert_true(line('.') > 4)
  call assert_notmatch('入口000', getline(4))
  return s:Focus()
endfunction

function! s:Remove(path) abort
  call assert_equal(0, delete(a:path))
  let g:simpletree_event = {'path': a:path}
  doautocmd <nomodeline> User SimpleTreeFileDeleted
  unlet g:simpletree_event
endfunction

let s:tmp = tempname()
call mkdir(s:tmp .. '/.git', 'p')
try
  execute 'cd ' .. fnameescape(s:tmp)
  call writefile(['one', 'second'], 'owner.txt')
  edit owner.txt
  call setline(1, 'unsaved')
  let s:owner = win_getid()
  for s:i in range(80)
    let s:file = printf('入口%03d.txt', s:i)
    call writefile(['test'], s:file)
    execute 'badd ' .. s:file
    call add(v:oldfiles, s:tmp .. '/' .. s:file)
  endfor
  SimpleFinderFiles 入口
  let s:panel = win_getid()
  call s:Wait(80)
  let s:files = s:Scroll(2)
  let s:above = matchstr(getline(4), '入口\d\+\.txt')
  call feedkeys("\<S-Right>", 'xt')
  let s:buffers = s:Scroll(4)
  let s:buffer = matchstr(getline(4), '入口\d\+\.txt')
  call feedkeys("\<S-Right>", 'xt')
  let s:recent = s:Scroll(6)
  call feedkeys("\<S-Right>", 'xt')
  call assert_match('Windows .*0 results', getline(1))

  " Rerank Recent and Buffers while neither is visible.
  call remove(v:oldfiles, 0)
  execute 'bwipeout ' .. bufnr(s:buffer)
  call feedkeys("\<S-Left>", 'xt')
  call assert_equal(s:recent, s:Focus())
  call feedkeys("\<S-Left>", 'xt')
  call assert_equal(s:buffers, s:Focus())

  " A cancelled file listing must not overwrite the last settled view.
  call feedkeys("\<S-Left>\<S-Right>\<S-Left>", 'xt')
  call s:Wait(80)
  call assert_equal(s:files, s:Focus())
  " A Tree refresh also follows the selected file when an earlier row goes.
  call s:Remove(s:tmp .. '/' .. s:above)
  call s:Wait(79)
  call assert_equal(s:files, s:Focus())

  " A deleted file must not redirect a fast Enter to a replacement row.
  call feedkeys("\<S-Right>", 'xt')
  call s:Remove(s:tmp .. '/' .. s:files[1])
  call feedkeys("\<S-Left>\<CR>", 'xt')
  call s:Wait(78)
  call assert_equal(s:panel, win_getid())
  call assert_equal(4, line('.'))
  call assert_match('Confirm new selection', getline('$'))
  call feedkeys("\<Down>", 'xt')
  call assert_notmatch('Confirm', getline('$'))

  " Changing a query, even during debounce, forgets old views.
  call feedkeys("\<S-Right>\<S-Right>x\<BS>\<S-Left>", 'xt')
  call assert_match('Buffers', getline(1))
  call assert_equal(4, line('.'))
  call feedkeys("\<Down>\<S-Right>\<Esc>", 'xt')
  SimpleFinderResume
  call feedkeys("\<S-Left>", 'xt')
  call assert_equal(4, line('.'))
  call feedkeys("\<Esc>", 'xt')

  " A display-relative path still belongs to the same recent file if the
  " owner and the finder change directory independently while cycling.
  call mkdir(s:tmp .. '/other')
  call writefile(['original'], 'stable.txt')
  call writefile(['different'], 'other/stable.txt')
  call insert(v:oldfiles, s:tmp .. '/stable.txt')
  SimpleFinderRecent stable
  call feedkeys("\<S-Left>", 'xt')
  lcd other
  call feedkeys("\<S-Right>\<C-v>", 'xt')
  call assert_equal('original', getline(1))
  close
  call assert_equal(s:owner, win_getid())
  SimpleFinderRecent stable
  call win_execute(s:owner, 'lcd other')
  call feedkeys("\<C-v>", 'xt')
  call assert_equal('original', getline(1))
  close
  lcd -

  " Same buffer, four splits. Renumbering and a new cursor must focus
  " the intended live window, with the newly collected location.
  split
  let s:target = win_getid()
  split
  let s:middle = win_getid()
  split
  let s:first = win_getid()
  call win_gotoid(s:owner)
  SimpleFinderWindows
  call feedkeys("\<Down>\<Down>\<S-Left>", 'xt')
  call win_execute(s:first, 'close')
  call win_execute(s:target, 'call cursor(2, 2)')
  call feedkeys("\<S-Right>", 'xt')
  call assert_match('^▸  T1 W2 .*second', getline('.'))
  call feedkeys("\<CR>", 'xt')
  call assert_equal([s:target, 2, 2], [win_getid(), line('.'), col('.')])

  SimpleFinderWindows
  let s:panel = win_getid()
  call feedkeys("\<S-Left>", 'xt')
  call win_execute(s:middle, 'close')
  call feedkeys("\<S-Right>\<CR>", 'xt')
  call assert_equal(s:panel, win_getid())
  call assert_match('Confirm new selection', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(s:target, win_getid())
  call assert_equal('unsaved', getline(1))
  call assert_equal(['one', 'second'], readfile('owner.txt'))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call simplefinder#Stop()
  execute 'cd ' .. fnameescape(s:repo)
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
