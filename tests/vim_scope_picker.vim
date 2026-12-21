" Real daemon, with either a picker spy or the adjacent SimpleFinder.
set nocompatible encoding=utf-8 hidden noswapfile nomore
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simpletreesitter_daemon_path = s:root .. '/target/debug/ts-hl-daemon'
let g:simpletreesitter_debounce = 5
let g:simpletreesitter_breadcrumb = 0
let g:simpletreesitter_symbol_jump_kinds = ['class']
let g:simplefinder_preview = 1
let s:real = $SIMPLETREESITTER_TEST_FINDER ==# '1'
let s:tmp = tempname()
call mkdir(s:tmp .. '/autoload', 'p')
let g:received = {}
runtime plugin/simpletreesitter.vim

function! s:Visible() abort
  return s:real ? bufname() ==# 'SimpleFinder' : !empty(g:received)
endfunction

function! s:Expect(expr) abort
  for i in range(400)
    if eval(a:expr) | return | endif
    sleep 10m
  endfor
  throw 'Timed out: ' .. a:expr .. ' ' .. execute('messages')
endfunction

function! s:State() abort
  let sid = getscriptinfo({'name': 'autoload/simpletreesitter.vim'})[0].sid
  return getscriptinfo({'sid': sid})[0].variables
endfunction

function! s:Check(lines) abort
  call s:Expect('s:Visible()')
  if s:real
    call feedkeys("\<C-l>", 'xt')
    silent! lclose
    call assert_equal(a:lines, map(getloclist(0), {_, item -> item.lnum}))
  else
    call assert_equal(a:lines, map(copy(g:received.items), {_, item -> item.lnum}))
    call assert_true(g:received.Validate(g:received.items[0]))
    let g:received = {}
  endif
endfunction

try
  call assert_equal(2, exists(':TsHlPickScope'))
  call assert_false(empty(maparg('<Plug>(simpletreesitter-pick-scope)', 'n')))
  call assert_match('SimpleFinder', execute('TsHlPickScope'))
  call assert_equal([':class'], getcompletion('TsHlPickScope :cl', 'cmdline'))
  call assert_equal([':field'], getcompletion('TsHlPickSymbol :fi', 'cmdline'))
  call assert_equal([], getcompletion('TsHlPickScope :fi', 'cmdline'))
  if s:real
    execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
    runtime plugin/simplefinder.vim
  else
    call writefile(['function! simplefinder#Pick(spec) abort',
          \ '  let g:received = deepcopy(a:spec)', 'endfunction'],
          \ s:tmp .. '/autoload/simplefinder.vim')
    execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplefinder.vim')
  endif
  enew
  call setline(1, ['class First:', '    def render(self):', '        return 1',
        \ '', 'class 第二:', '    def render(self):', '        return 2'])
  call cursor(7, 1)
  setfiletype python
  let s:win = win_getid()
  let s:buf = bufnr()
  " An in-flight picker cannot replace a newer scope request.
  TsHlPickSymbol :field
  TsHlPickScope
  call s:Expect('s:Visible()')
  if s:real
    call assert_match('render', getline(4))
    call assert_match('第二', getline(5))
    call assert_notmatch('First', join(getline(4, '$')))
  else
    call assert_match('render', g:received.items[0].display)
    let s:row = g:received.items[0]
    let s:Validate = g:received.Validate
  endif
  call s:Check([6, 5])
  " At the daemon limit the all-kinds response may have been truncated
  " before the requested class. Exercise the boundary without 100k rows.
  let s:id = getscriptinfo({'name': 'autoload/simpletreesitter.vim'})[0].sid
  let s:Covers = function(printf('<SNR>%d_SymbolsCover', s:id))
  call assert_true(s:Covers(['class'], [], 99999))
  call assert_false(s:Covers(['class'], [], 100000))
  call assert_true(s:Covers(['class'], ['class'], 100000))
  call assert_false(s:Covers(['class'], ['method'], 1))
  let s:Narrow = function(printf('<SNR>%d_NarrowPicker', s:id))
  let s:req = {'scope': v:false, 'kind': 'method', 'kinds': ['class', 'method']}
  call assert_false(s:Narrow(s:req, s:req.kinds, 99999))
  call assert_true(s:Narrow(s:req, s:req.kinds, 100000))
  call assert_equal(['method'], s:req.kinds)
  call assert_false(s:Narrow(s:req, s:req.kinds, 100000), 'no retry loop')
  call assert_false(s:Narrow({'scope': v:true}, ['class', 'method'], 100000))
  call assert_equal(s:win, win_getid())
  call assert_equal([7, 1], getcurpos()[1:2])
  call cursor(3, 1)
  if s:real
    if get(g:, 'simplefinder_pick_validate', 0)
      let s:previous = getloclist(0, {'id': 0, 'changedtick': 0})
      SimpleFinderResume
      call feedkeys("\<C-l>", 'xt')
      call assert_true(s:Visible(), 'cannot export a scope from a stale cursor')
      call feedkeys("\<Esc>", 'xt')
      call assert_equal(s:previous, getloclist(0, {'id': 0, 'changedtick': 0}))
    endif
  else
    call assert_false(s:Validate(s:row), 'old cursor')
  endif
  call cursor(7, 1)
  if !s:real
    setlocal noendofline
    call assert_false(s:Validate(s:row), 'old endofline')
    setlocal endofline
  endif
  call assert_match('Unknown symbol kind', execute('TsHlPickScope :invalid'))
  TsHlPickScope :class
  call s:Check([5])
  TsHlPickSymbol :class
  call s:Check([1, 5])
  TsHlPickSymbol :method
  call s:Check([2, 6])
  TsHlPickSymbol :class 第二
  call s:Expect('s:Visible()')
  if s:real
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:buf, 5, 7], [bufnr(), line('.'), col('.')])
  else
    call assert_equal('第二', g:received.query)
    let g:received = {}
  endif

  " Rust impl names have a parser-supplied position but no enclosing
  " struct declaration. The cached command must not refetch all symbols.
  let g:simpletreesitter_breadcrumb = 1
  enew
  call setline(1, ['struct User;', 'impl User {', '    fn greet(&self) {', '    }', '}'])
  call cursor(4, 1)
  setfiletype rust
  call s:Expect('simpletreesitter#BreadcrumbParts() ==# ["User", "greet"]')
  let s:req = s:State().s_next_symbol_request_id
  TsHlPickScope
  call assert_true(s:Visible(), 'scope reuses current breadcrumb synchronously')
  call assert_equal(s:req, s:State().s_next_symbol_request_id)
  call s:Check([3, 2])

  " A viewport can exclude enclosing definitions. Request a complete
  " symbol set for the explicit command, even if the breadcrumb is empty.
  enew
  let g:simpletreesitter_symbols_view_margin = 4
  let g:simpletreesitter_outline_scan_max_items = 40
  let g:simpletreesitter_outline_max_items = 20
  call setline(1, ['class Huge:', '    def long_method(self):']
        \ + repeat(['        value = 1'], 300))
  call cursor(250, 1)
  setfiletype python
  call s:Expect('get(get(s:State().s_breadcrumb_cache, win_getid(), {}), ''buf'', 0) == bufnr()')
  TsHlPickScope
  call s:Check([2, 1])
  let s:old = getloclist(0)
  call setline(1, 'class Other:')
  TsHlPickScope
  call cursor(2, 1)
  sleep 300m
  call assert_false(s:Visible(), 'cursor moved before reply')
  call assert_equal(s:old, getloclist(0))

  " The same buffer and cursor in another split are still a different request.
  split
  let s:other = win_getid()
  wincmd p
  call setline(1, 'class Latest:')
  TsHlPickScope
  call win_gotoid(s:other)
  sleep 300m
  call assert_equal(s:other, win_getid())
  call assert_false(s:Visible(), 'another split cannot inherit the request')
catch
  call assert_report(v:exception .. ' at ' .. v:throwpoint)
finally
  call simpletreesitter#Disable()
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
