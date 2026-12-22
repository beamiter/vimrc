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

  " Cold :method searches still need both owners, even when the class and
  " method names coincide across subtrees and the source is unsaved.
  enew
  let s:buf = bufnr()
  call setline(1, ['class First:', '    class Panel:', '        def render(self): pass',
        \ 'class 第二:', '    class Panel:', '        def render(self): pass'])
  setfiletype python
  TsHlPickSymbol :method 第二.Panel.render
  call s:Wait()
  if s:real
    call assert_match('第二\.Panel\.render', getline(4))
    call assert_notmatch('First', join(getline(4, '$')))
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:buf, 6, 13], [bufnr(), line('.'), col('.')])
  else
    call assert_equal('第二.Panel.render', g:received.query)
    call assert_equal(['method First.Panel.render', 'method 第二.Panel.render'],
          \ map(copy(g:received.items), {_, item -> item.text}))
    call assert_equal(['render', '第二.Panel.render'],
          \ g:received.items[1][g:received.exact_key])
    let g:received = {}
  endif
  " Switching filters can reuse the exact same parser data. Qualification
  " must never modify names in the shared cache.
  TsHlPickSymbol :class 第二.Panel
  call assert_true(s:Visible(), 'the context is already cached')
  if s:real
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:buf, 5, 11], [bufnr(), line('.'), col('.')])
  else
    call assert_equal('class 第二.Panel', g:received.items[-1].text)
    call assert_true(empty(filter(copy(s:Cached().symbols), {_, item -> item.name =~# '\.'})))
    let g:received = {}
  endif

  " Same-line siblings, a multibyte prefix and an impl owner that is not
  " itself a covering declaration. Byte columns must still land on run.
  enew
  let s:buf = bufnr()
  let s:line = 'mod 左 { impl View { fn run() {} } } mod 右 { impl View { fn run() {} } }'
  call setline(1, s:line)
  setfiletype rust
  TsHlPickSymbol 右::View::run
  call s:Wait()
  let s:column = strridx(s:line, 'run') + 1
  " The full cache remains available by source buffer even if the picker
  " now owns the cursor. Positions use byte columns after multibyte text.
  let s:snapshot = simpletreesitter#SymbolSnapshot(s:buf)
  call assert_true(s:snapshot.available)
  call assert_false(s:snapshot.partial)
  call assert_equal(s:column, s:snapshot.items[-1].column)
  call assert_equal('run', s:snapshot.items[-1].name)
  if s:real
    call assert_match('右::View::run', getline(4))
    call feedkeys("\<CR>", 'xt')
    call assert_equal([s:buf, 1, s:column], [bufnr(), line('.'), col('.')])
  else
    call assert_equal('method 右::View::run', g:received.items[-1].text)
    call assert_equal(s:column, g:received.items[-1].col)
    let g:received = {}
  endif

  " An exact leaf beats a shorter fuzzy prefix even deep in a scope.
  enew
  call setline(1, ['def rendering(): pass', 'class RenderPanel:',
        \ '    def render(self): pass'])
  setfiletype python
  TsHlPickSymbol render
  call s:Wait()
  if s:real
    call assert_match('RenderPanel\.render', getline(4))
    call feedkeys("\<CR>", 'xt')
    call assert_equal(3, line('.'))
  else
    call assert_equal('render', g:received.items[-1].names[0])
    let g:received = {}
  endif

  " Large generated inputs retain complete, nearest components. A long
  " UTF-8 qualifier must not cost us a single byte of the target itself.
  let s:id = getscriptinfo({'name': 'autoload/simpletreesitter.vim'})[0].sid
  let s:Name = function(printf('<SNR>%d_PickerName', s:id))
  let s:stack = []
  for s:i in range(1, 9)
    call s:Name({'lnum': s:i, 'col': 1, 'name': string(s:i), 'kind': 'class',
          \ 'end_lnum': 30, 'end_col': 1}, s:stack, '.')
  endfor
  let s:leaf = {'lnum': 10, 'col': 1, 'name': '目标', 'kind': 'field'}
  call assert_equal('2.3.4.5.6.7.8.9.目标', s:Name(s:leaf, s:stack, '.'))
  let s:leaf.container_name = repeat('名', 42)
  call assert_equal(s:leaf.container_name .. '::目标', s:Name(s:leaf, [], '::'))
  let s:leaf.container_name ..= '名'
  call assert_equal('目标', s:Name(s:leaf, [], '::'))
finally
  call simpletreesitter#Disable()
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/tmp/simpletreesitter-picker-errors.log')
  cquit
endif
qa!
