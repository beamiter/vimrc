" Change source without leaving the pane, losing the query or changing root.
set nocompatible encoding=utf-8 nomore noswapfile nohidden columns=145 lines=40
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_daemon_path = s:root .. '/target/debug/simplefinder-daemon'
if !executable(g:simplefinder_daemon_path)
  let g:simplefinder_daemon_path = s:root .. '/lib/simplefinder-daemon'
endif
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 41
runtime plugin/simplefinder.vim
nnoremap <C-Right> <C-w>5>
nnoremap <S-Right> :echo 'global'<CR>
let s:tmp = tempname()
call mkdir(s:tmp .. '/app/.git', 'p')
let s:file = s:tmp .. '/app/入口.txt'
call writefile(['one', 'two'], s:file)
call writefile(['x'], s:tmp .. '/app/入口2.txt')
call writefile(['x'], s:tmp .. '/入口-outside.txt')
try
  execute 'cd ' .. fnameescape(s:tmp)
  execute 'edit ' .. fnameescape(s:file)
  call setline(1, 'unsaved')
  let s:owner = win_getid()
  let s:layout = winlayout()
  SimpleFinderBuffers 入口
  let s:panel = win_getid()
  call assert_match('Shift+←/→', getline('$'))
  call assert_equal('<C-W>5>', toupper(maparg('<C-Right>', 'n')))
  call assert_false(empty(popup_list()))
  call feedkeys("\<C-e>\<Left>\<Tab>", 'xt')
  call assert_match('1 marked', getline(1))
  for s:title in ['Recent Files', 'Windows', 'Files']
    call feedkeys("\<S-Right>", 'xt')
    call assert_match(s:title, getline(1))
    call assert_notmatch('marked', getline(1))
    call assert_match('入▁口', getline(2))
    call assert_equal(s:panel, win_getid())
    call assert_equal([], popup_list())
  endfor
  for s:i in range(150)
    if getline(1) !~# 'searching'
      break
    endif
    sleep 20m
  endfor
  call assert_match('2 results', getline(1))
  call assert_notmatch('outside', join(getline(4, '$')))
  call feedkeys("\<S-Left>x", 'xt')
  call assert_match('Windows', getline(1))
  call assert_match('入x▁口', getline(2))
  call feedkeys("\<Esc>", 'xt')
  call assert_equal(s:layout, winlayout())
  call assert_equal(s:owner, win_getid())
  call assert_equal('unsaved', getline(1))
  " No late callback or pending Enter from Files can accept a buffer.
  SimpleFinderFiles 入口:2:2
  call feedkeys("\<CR>\<S-Right>", 'xt')
  sleep 100m
  call assert_match('Buffers', getline(1))
  call assert_match('入口:2:2▁', getline(2))
  call feedkeys("\<CR>", 'xt')
  call assert_equal([s:owner, 2, 2], [win_getid(), line('.'), col('.')])
  " The shared scratch buffer must release its maps for unrelated pickers.
  call simplefinder#Pick({'title': 'Windows', 'items': [{'text': 'custom'}]})
  call assert_equal(":echo 'global'<CR>", maparg('<S-Right>', 'n'))
  call assert_notmatch('Shift+', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  let g:vimrc_remote_workspace = {'id': 1}
  SimpleFinderBuffers
  call assert_equal('', maparg('<S-Left>', 'n'))
  call feedkeys("\<Esc>", 'xt')
  unlet g:vimrc_remote_workspace
  SimpleFinderRecent
  let g:simpleremote_status = 'connecting host'
  call feedkeys("\<S-Right>", 'xt')
  call assert_match('Recent Files', getline(1))
  call assert_match('unavailable', getline('$'))
  unlet g:simpleremote_status
  let g:simpleremote_workspace = {'id': 1, 'kind': 'ssh', 'target': 'test', 'root': '/project'}
  doautocmd <nomodeline> User SimpleRemoteConnected
  call assert_equal(":echo 'global'<CR>", maparg('<S-Right>', 'n'))
  call assert_notmatch('Shift+', getline('$'))
  unlet g:simpleremote_workspace
  doautocmd <nomodeline> User SimpleRemoteDisconnected
  call assert_equal('', maparg('<S-Left>', 'n'))
  call feedkeys("\<C-c>", 'xt')
  call assert_equal(s:owner, win_getid())
  call assert_equal(['one', 'two'], readfile(s:file))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  execute 'cd ' .. fnameescape(s:root)
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
