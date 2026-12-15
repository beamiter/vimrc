" Real parser, with either a small picker spy or the adjacent SimpleFinder.
set nocompatible encoding=utf-8 hidden noswapfile nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simpletreesitter_daemon_path = s:root .. '/target/debug/ts-hl-daemon'
let g:simpletreesitter_debounce = 5
let g:simpletreesitter_symbol_jump_kinds = ['class']
let g:simplefinder_preview = 1
let g:simplefinder_panel_width = 38
let s:real = $SIMPLETREESITTER_TEST_FINDER ==# '1'
let s:dir = tempname()
call mkdir(s:dir .. '/autoload', 'p')
let g:received = {}
runtime plugin/simpletreesitter.vim

function! s:Visible() abort
  return s:real ? bufname() ==# 'SimpleFinder' : !empty(g:received)
endfunction

function! s:Wait() abort
  for i in range(300)
    if s:Visible()
      return
    endif
    sleep 10m
  endfor
  throw 'Missing symbol picker ' .. execute('messages')
endfunction

function! s:Cached() abort
  let sid = getscriptinfo({'name': 'autoload/simpletreesitter.vim'})[0].sid
  return get(getscriptinfo({'sid': sid})[0].variables.s_full_symbol_cache, s:buf, {})
endfunction

try
  call assert_equal(2, exists(':TsHlPickSymbol'))
  call assert_false(empty(maparg('<Plug>(simpletreesitter-pick-symbol)', 'n')))
  call assert_match('SimpleFinder', execute('TsHlPickSymbol'))
  if s:real
    execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
    runtime plugin/simplefinder.vim
  else
    call writefile(['function! simplefinder#Pick(spec) abort',
          \ '  let g:received = deepcopy(a:spec)', 'endfunction'],
          \ s:dir .. '/autoload/simplefinder.vim')
    execute 'source ' .. fnameescape(s:dir .. '/autoload/simplefinder.vim')
  endif
  enew
  call setline(1, ['class First:', '    def render(self):', '        return "中"',
        \ '', 'class Second:', '    def render(self):', '        return 2'])
  setfiletype python
  let s:buf = bufnr()
  let s:source = win_getid()
  call setloclist(0, [{'lnum': 4, 'text': 'existing'}])
  let s:loc = getloclist(0)
  let s:qf = getqflist()
  TsHlPickSymbol render
  split
  let s:other = win_getid()
  sleep 250m
  call assert_false(s:Visible(), 'leaving the source split cancels a late result')
  call assert_equal(s:other, win_getid())
  close
  call assert_equal(s:source, win_getid())
  call setline(7, '        return "modified"')
  TsHlPickSymbol Second render
  call s:Wait()
  if s:real
    call assert_match('Second.*render', getline(4))
    call assert_notmatch('First', join(getline(4, '$')))
    call assert_true(!empty(popup_list()), 'unsaved buffer has a preview')
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:buf, 6], [bufnr(), line('.')])
  else
    call assert_equal('Second render', g:received.query)
    let s:rows = filter(copy(g:received.items), {_, v -> v.display =~# 'render'})
    call assert_equal(2, len(s:rows), 'jump kind filters do not hide methods')
    call assert_match('First.*render', s:rows[0].display)
    call assert_match('Second.*render', s:rows[1].display)
    call assert_equal([s:buf, 6, b:changedtick],
          \ [s:rows[1].bufnr, s:rows[1].lnum, s:rows[1].changedtick])
    let g:received = {}
  endif
  call assert_equal(s:loc, getloclist(0))
  call assert_equal(s:qf, getqflist())
  TsHlPickSymbol First
  call assert_true(s:Visible(), 'same-revision picker uses the full cache synchronously')
  if s:real
    call feedkeys("\<Esc>", 'xt')
  else
    let s:spec = g:received
    call assert_true(s:spec.Validate(s:spec.items[0]))
    let g:received = {}
  endif
  let s:tick = b:changedtick
  let s:rev = s:Cached().revision
  setlocal filetype=rust
  call assert_equal(s:tick, b:changedtick)
  TsHlSymbols class
  call assert_equal(s:source, win_getid(), 'never open cached Python classes in Rust')
  for i in range(300)
    if get(s:Cached(), 'revision', s:rev) != s:rev
      break
    endif
    sleep 10m
  endfor
  call assert_notequal(s:rev, s:Cached().revision)
  call assert_equal([], filter(copy(s:Cached().symbols), {_, sym -> sym.kind ==# 'class'}))
  call assert_equal(s:loc, getloclist(0))
  if s:real
    if get(g:, 'simplefinder_pick_validate', 0)
      SimpleFinderResume
      call feedkeys("\<CR>", 'xt')
      call assert_true(s:Visible(), 'resumed symbols for an old parser have expired')
      call feedkeys("\<Esc>", 'xt')
    endif
  else
    call assert_false(s:spec.Validate(s:spec.items[0]))
  endif
  setlocal filetype=python
  call setline(1, 'class New:')
  TsHlPickSymbol New
  call setline(1, 'class Newer:')
  sleep 250m
  call assert_false(s:Visible(), 'an edit invalidates the pending request')
finally
  call simpletreesitter#Disable()
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/tmp/simpletreesitter-picker-errors.log')
  cquit
endif
qa!
