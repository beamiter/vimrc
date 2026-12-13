" Bookmark selection must leave persisted marks and the user's quickfix alone.
set nocompatible encoding=utf-8 hidden nomore lines=42 columns=142
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:real = $SIMPLETREE_TEST_FINDER ==# '1'
let s:tmp = tempname()
let g:simpletree_bookmarks_file = s:tmp .. '/bookmarks.json'
let g:simpletree_state_file = s:tmp .. '/state.json'
let g:simpletree_daemon_path = s:root .. '/target/release/simpletree-daemon'
if !executable(g:simpletree_daemon_path)
  let g:simpletree_daemon_path = s:root .. '/lib/simpletree-daemon'
endif
let g:simpletree_git_status = 0
let g:simpletree_choose_window = 0
let g:simpletree_root_locked = 1
let g:simplefinder_panel_width = 38
let s:sub = s:tmp .. '/文档'
let s:other = s:tmp .. '/other'
let s:file = s:sub .. '/file [1] #.md'
let s:second = s:other .. '/file [1] #.md'
let s:gone = s:tmp .. '/removed'
let s:marks = sort([s:file, s:second, s:gone, s:sub, s:other])
call mkdir(s:sub, 'p')
call mkdir(s:other, 'p')
call writefile(['one'], s:file)
call writefile(['two'], s:second)
call writefile([json_encode(s:marks)], g:simpletree_bookmarks_file)
runtime plugin/simpletree.vim
call assert_match('SimpleFinder', execute('SimpleTreePickBookmark'))
call assert_match('SimpleTreePickBookmark', maparg('<Plug>(simpletree-pick-bookmark)', 'n'))
if s:real
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
  runtime plugin/simplefinder.vim
else
  call mkdir(s:tmp .. '/autoload', 'p')
  call writefile(['function! simplefinder#Pick(spec) abort',
        \ '  let g:received = deepcopy(a:spec)', 'endfunction'], s:tmp .. '/autoload/simplefinder.vim')
  execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplefinder.vim')
endif
function! s:Choose(path, mode) abort
  if s:real
    call feedkeys(a:mode ==# 'vsplit' ? "\<C-v>" : "\<CR>", 'xt')
  else
    let l:row = filter(copy(g:received.items), {_, v -> v.path ==# a:path})[0]
    call g:received.Accept(l:row, a:mode)
  endif
endfunction
try
  call setqflist([{'filename': s:tmp .. '/keep', 'lnum': 1, 'text': 'existing list'}])
  let s:qf = getqflist()
  SimpleTreePickBookmark file文档
  if s:real
    call assert_match('文档', getline(4))
    call assert_notmatch('other', join(getline(4, '$')))
  else
    call assert_equal('file文档', g:received.query)
    call assert_equal(4, len(g:received.items))
  endif
  call s:Choose(s:file, 'edit')
  call assert_equal(s:file, expand('%:p'))
  call setline(1, 'unsaved')
  SimpleTreePickBookmark file文档
  call s:Choose(s:file, 'edit')
  call assert_equal('unsaved', getline(1))
  call assert_equal(1, winnr('$'))
  SimpleTreePickBookmark fileother
  call s:Choose(s:second, 'vsplit')
  call assert_equal(s:second, expand('%:p'))
  call assert_equal(2, winnr('$'))
  close
  SimpleTreePickBookmark 文档/
  call s:Choose(s:sub, 'edit')
  call assert_equal('simpletree', &filetype)
  call assert_equal(s:sub, simpletree#GetRoot())
  SimpleTreePickBookmark other/
  call s:Choose(s:other, 'edit')
  call assert_equal(s:sub, simpletree#GetRoot(), 'honour root lock')
  call simpletree#OnToggleRootLock()
  SimpleTreePickBookmark other/
  call s:Choose(s:other, 'edit')
  call assert_equal(s:other, simpletree#GetRoot())
  SimpleTreePickBookmark fileother
  call delete(s:second)
  call s:Choose(s:second, 'edit')
  call assert_equal('simpletree', &filetype, 'never create a vanished file')
  SimpleTreePickBookmark file文档
  call s:Choose(s:file, 'edit')
  call assert_equal('unsaved', getline(1))
  call assert_equal('simpletree', getbufvar(bufnr('SimpleTree'), '&filetype'))
  call assert_equal(s:marks, simpletree#BookmarkList())
  call assert_equal(s:marks, json_decode(readfile(g:simpletree_bookmarks_file)[0]))
  call assert_equal(s:qf, getqflist())
finally
  SimpleTreeClose
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
