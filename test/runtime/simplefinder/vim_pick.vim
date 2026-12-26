" The public picker API, the sources built on it, and the <Plug> targets.
"
" simplefinder#Pick() is the entry point a user or another plugin can add a
" source through; the marks, jumplist and quickfix sources are written against
" it rather than beside it, so if the API rots they rot with it.  A row that
" carries a location needs no source-specific code to be opened, previewed or
" exported -- these assertions are what says so.
"
" Run:  vim -Nu NONE -n -i NONE -es -S tests/vim_pick.vim

set nocompatible
set nomore

let s:root = fnamemodify(expand('<sfile>'), ':p:h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
call delete(s:root .. '/tests/pick-errors.log')

let g:simplefinder_preview = 0
let g:simplefinder_close_on_select = 1
runtime plugin/simplefinder.vim

function! s:Panel() abort
  let l:buf = bufnr('SimpleFinder')
  return l:buf > 0 ? join(getbufline(l:buf, 1, '$'), "\n") : ''
endfunction

function! s:Visible() abort
  for l:win in getwininfo()
    if bufname(l:win.bufnr) ==# 'SimpleFinder'
      return 1
    endif
  endfor
  return 0
endfunction

let s:file = tempname() .. '.txt'
call writefile(['alpha line', 'bravo line', 'charlie line', 'delta line'], s:file)
execute 'edit! ' .. fnameescape(s:file)
let s:bufnr = bufnr('%')

" ------------------------------------------------------------- <Plug> maps ---

for s:name in ['files', 'gitfiles', 'grep', 'igrep', 'grep-word', 'buffers',
      \ 'recent', 'lines', 'help', 'symbols', 'marks', 'jumps', 'quickfix',
      \ 'loclist', 'resume']
  call assert_true(!empty(maparg('<Plug>(simplefinder-' .. s:name .. ')', 'n')),
        \ '<Plug>(simplefinder-' .. s:name .. ') is defined')
endfor
call assert_true(!empty(maparg('<Plug>(simplefinder-grep-visual)', 'x')),
      \ 'the Visual-mode <Plug> target is still there')

" ------------------------------------------------------------- Pick() API ---

let g:pick_accepted = []
function! PickAccept(item, openmode) abort
  call add(g:pick_accepted, [a:item.display, a:openmode])
endfunction

call simplefinder#Pick({
      \ 'title': 'Colours',
      \ 'items': [{'display': 'crimson'}, {'display': 'cobalt'}, {'display': 'ochre'}],
      \ 'Accept': function('PickAccept'),
      \ })
call assert_true(s:Visible(), 'Pick() opens the panel')
call assert_match('Colours', s:Panel(), 'the picker title is the panel title')
call assert_match('crimson', s:Panel(), 'the rows are drawn')
call assert_notmatch(' qf ', getline('$'), 'non-location actions do not advertise quickfix')

" Typing narrows through the same fuzzy filter every local source uses.
call feedkeys('ochr', 'xt')
sleep 100m
call assert_match('ochre', s:Panel(), 'the query narrows a picker')
call assert_notmatch('crimson', s:Panel(), 'and drops what does not match')

call feedkeys("\<CR>", 'xt')
call assert_equal([['ochre', 'edit']], g:pick_accepted,
      \ 'Accept receives the chosen item and how it was opened')
call assert_false(s:Visible(), 'the panel closes on select')

" Compact providers can leave the source in view by default. CTRL-E still
" toggles the preview, and a new picker gets its own initial setting.
let g:simplefinder_preview = 1
let s:panel_width = g:simplefinder_panel_width
let g:simplefinder_panel_width = 38
let s:preview = [{'display': 'shell', 'preview_lines': ['launch directory']}]
call simplefinder#Pick({'items': s:preview, 'initial_preview': v:false})
call assert_equal([], popup_list())
call feedkeys("\<C-e>", 'xt')
call assert_equal(1, len(popup_list()))
call feedkeys("\<Esc>", 'xt')
SimpleFinderResume
call assert_equal([], popup_list())
call feedkeys("\<Esc>", 'xt')
call simplefinder#Pick({'items': s:preview})
call assert_equal(1, len(popup_list()))
call assert_equal(1, g:simplefinder_preview)
call feedkeys("\<Esc>", 'xt')
let g:simplefinder_preview = 0
let g:simplefinder_panel_width = s:panel_width

" A symbol picker can supply a first query. Accepting immediately after
" typing through the debounce must use the final query, including on resume.
let g:simplefinder_debounce_ms = 250
call simplefinder#Pick({'title': 'Kinds', 'query': 'item', 'hint': "Pick kind\nliteral",
      \ 'items': [{'display': 'other'}, {'display': 'item1'}, {'display': 'item2'}],
      \ 'Accept': function('PickAccept')})
call assert_notmatch('other', s:Panel())
call feedkeys("2\<CR>", 'xt')
call assert_equal(['item2', 'edit'], g:pick_accepted[-1])
SimpleFinderResume
call assert_match('item2', s:Panel())
call assert_equal(' Pick kind^@literal', getline('$'))
call assert_notmatch('item1', s:Panel())
call feedkeys("\<Esc>", 'xt')
unlet g:simplefinder_debounce_ms

" A term after a long shortcut should beat a fuzzy prefix. Alias lists are
" snapshots too. Resuming and typing a fresh filter keep the same priority.
let s:aliases = ['map']
call simplefinder#Pick({'title': 'Actions', 'key': 'search', 'exact_key': 'aliases',
      \ 'items': [{'display': 'maps', 'search': 'maps'},
      \           {'display': 'map settings', 'search': 'map settings', 'aliases': 'map'},
      \           {'display': 'toggle', 'search': 'toggle mini map', 'aliases': s:aliases}],
      \ 'Accept': function('PickAccept')})
let s:aliases[0] = 'replaced'
call feedkeys("map\<CR>", 'xt')
call assert_equal(['toggle', 'edit'], g:pick_accepted[-1])
SimpleFinderResume
call assert_match('toggle', getline(4))
call assert_match('maps', getline(5))
call feedkeys("s\<CR>", 'xt')
call assert_equal(['maps', 'edit'], g:pick_accepted[-1])

" A picker without an Accept jumps to the location its rows carry -- no
" source-specific code involved.
execute 'edit! ' .. fnameescape(s:file)
call simplefinder#Pick({
      \ 'title': 'Places',
      \ 'items': [{'display': 'third', 'bufnr': s:bufnr, 'lnum': 3, 'col': 1}],
      \ })
call assert_match('open', getline('$'), 'a fresh picker uses its own footer')
call feedkeys("\<CR>", 'xt')
call assert_equal(3, line('.'), 'a location row opens at its line')

" Snapshot providers can guard against stale jumps or partially exported
" locations after another window changes the buffer.
call simplefinder#Pick({'title': 'Snapshot', 'items': [
      \ {'display': 'line 1', 'bufnr': s:bufnr, 'lnum': 1, 'changedtick': b:changedtick},
      \ {'display': 'line 3', 'bufnr': s:bufnr, 'lnum': 3, 'changedtick': b:changedtick}]})
let s:before = getqflist()
call setbufline(s:bufnr, 1, 'alpha line')
call feedkeys("\<C-q>\<CR>", 'xt')
call assert_true(s:Visible(), 'stale selection keeps the panel open')
call assert_match('Buffer changed', s:Panel())
call assert_equal(s:before, getqflist(), 'stale exports never replace quickfix')
call feedkeys("\<Esc>", 'xt')
setlocal nomodified

" Stale provider data and callback exceptions must not allow partial exports.
call assert_equal(1, g:simplefinder_pick_validate)
function! ValidateProvider(row) abort
  if g:provider_state ==# 'error'
    throw 'provider disconnected'
  endif
  return g:provider_state ==# 'ready' || a:row.lnum == 1
endfunction
let g:provider_state = 'ready'
let s:meta = {'diagnostic': {'code': 'W32'}}
call simplefinder#Pick({'title': 'Diagnostics', 'Validate': function('ValidateProvider'),
      \ 'items': [{'display': 'first', 'bufnr': s:bufnr, 'lnum': 1, 'col': 1},
      \ {'display': 'second', 'bufnr': s:bufnr, 'lnum': 2, 'col': 1, 'end_lnum': 2,
      \ 'end_col': 4, 'type': 'W', 'module': 'comptest', 'nr': 32, 'user_data': s:meta}]})
let s:prior = getqflist({'id': 0, 'changedtick': 0})
let g:provider_state = 'stale'
call feedkeys("\<C-q>\<C-j>\<Tab>\<C-l>\<C-v>", 'xt')
call assert_true(s:Visible())
call assert_match('Result expired', s:Panel())
call assert_equal(s:prior, getqflist({'id': 0, 'changedtick': 0}))
call feedkeys("\<Esc>", 'xt')
SimpleFinderResume
let g:provider_state = 'error'
call feedkeys("\<CR>", 'xt')
call assert_true(s:Visible(), 'resume reuses provider validation')
let g:provider_state = 'ready'
call feedkeys("\<C-q>", 'xt')
cclose
call assert_equal(s:meta, getqflist()[1].user_data)
let s:meta.diagnostic.code = 'changed'
call assert_equal('W32', getqflist()[1].user_data.diagnostic.code)
SimpleFinderQuickfix comptest
call assert_match('warning 32 comptest', getline(4))
call feedkeys("\<C-l>", 'xt')
lclose
call assert_equal([getqflist()[1]], getloclist(0))
SimpleFinderLoclist warning
call assert_match('comptest', getline(4))
call feedkeys("\<Esc>", 'xt')

" Rows with neither display nor location still render: `text` and `path` are
" the obvious fallbacks, and nothing throws when <CR> has nowhere to go.
call simplefinder#Pick({'items': [{'text': 'from text'}, {'path': '/tmp/from-path'}]})
call assert_match('from text', s:Panel(), 'display falls back to text')
call assert_match('from-path', s:Panel(), 'and then to path')
call feedkeys("\<CR>", 'xt')

" A malformed spec is reported, not thrown.
call simplefinder#Pick({'title': 'Broken', 'items': 'not a list'})
call assert_notmatch('Broken', s:Panel(), 'a malformed spec does not open a panel')

" ----------------------------------------------------------------- marks ---

execute 'edit! ' .. fnameescape(s:file)
normal! 2G
normal! ma
normal! 4G
normal! mB
SimpleFinderMarks
call assert_match('Marks', s:Panel(), 'the marks panel opens')
call assert_match('a .*:2', s:Panel(), 'a buffer-local mark is listed with its line')
call assert_match('B .*:4', s:Panel(), 'a global mark is listed too')
call assert_match('bravo line', s:Panel(), 'the line the mark points at is shown')

" Cursor bookkeeping marks ('. '^ '" '< '>) are not places anyone set.
call assert_notmatch("^ *[.^\"<>] ", s:Panel(), 'automatic marks are left out')

normal! 1G
call feedkeys("\<CR>", 'xt')
call assert_equal(2, line('.'), 'opening a mark jumps to it')

" A mark's file name is a name, not an expression.  Marks() ran it through
" expand() -- a wildcard, environment-variable, %/#-special and backtick
" expander -- so a mark set in `lit$HOME.txt` was listed, previewed and
" exported to quickfix under `lit/home/you.txt`, a path nothing can open.
let s:magic = fnamemodify(s:file, ':h') .. '/lit$HOME.txt'
call writefile(['one', 'marked line', 'three'], s:magic)
call assert_notequal(s:magic, expand(s:magic),
      \ 'the fixture is a name expand() really does mangle')
execute 'edit! ' .. fnameescape(s:magic)
normal! 2G
normal! mC
let s:magic_bufnr = bufnr('%')
execute 'edit! ' .. fnameescape(s:file)
" Marks on a file with no loaded buffer are the normal cross-session case, and
" the one where only the name is left to go on.
execute 'bdelete! ' .. s:magic_bufnr
SimpleFinderMarks
call assert_match('C .*lit\$HOME\.txt:2', s:Panel(),
      \ 'a mark is listed under the file name it was set in')
call assert_notmatch('lit/', s:Panel(),
      \ 'and that name is not run through an environment-variable expander')
call feedkeys("\<Esc>", 'xt')
call delete(s:magic)

" ------------------------------------------------------------------ jumps ---

execute 'edit! ' .. fnameescape(s:file)
normal! 1G
normal! 4G
normal! 2G
SimpleFinderJumps
call assert_match('Jumps', s:Panel(), 'the jumps panel opens')
call assert_match('line', s:Panel(), 'jump rows carry the line they point at')
call feedkeys("\<Esc>", 'xt')

" --------------------------------------------------------------- quickfix ---

call setqflist([], ' ', {'title': 'fixture', 'items': [
      \ {'bufnr': s:bufnr, 'lnum': 3, 'col': 1, 'text': 'charlie hit'},
      \ {'bufnr': s:bufnr, 'lnum': 4, 'col': 1, 'text': 'delta hit'},
      \ ]})
execute 'edit! ' .. fnameescape(s:file)
normal! 1G
SimpleFinderQuickfix
call assert_match('Quickfix: fixture', s:Panel(),
      \ 'the quickfix list title is carried into the panel')
call assert_match('charlie hit', s:Panel(), 'quickfix entries are rows')
call feedkeys('delta', 'xt')
sleep 100m
call feedkeys("\<CR>", 'xt')
call assert_equal(4, line('.'), 'choosing a quickfix row jumps to it')

let g:result_events = 0
autocmd User SimpleResultsChanged let g:result_events += 1
autocmd User SimpleResultsChanged throw 'broken result observer'
call setqflist([], ' ', {'title': 'diagnostics', 'items': [
      \ {'bufnr': s:bufnr, 'lnum': 2, 'col': 1, 'end_lnum': 2, 'end_col': 4,
      \ 'text': '  test warning  ', 'type': 'W', 'nr': 37, 'module': 'tests',
      \ 'user_data': {'origin': 'diagnostic'}},
      \ {'bufnr': s:bufnr, 'lnum': 3, 'text': 'unrelated'}]})
let s:diagnosis = getqflist()[0]
call setqflist([], ' ', {'title': 'later list', 'items': []})
silent colder
SimpleFinderQuickfix
try
  call feedkeys("warning\<C-q>", 'xt')
catch
  call assert_report('observer escaped quickfix export: ' .. v:exception)
endtry
call assert_equal('quickfix', &buftype, 'observer exception suppressed copen')
call assert_equal([s:diagnosis], getqflist(), 'round-trip metadata and whitespace')
call assert_equal(1, g:result_events)
cclose
silent colder
call assert_equal('later list', getqflist({'title': 0}).title)
silent cnewer
call setqflist([], ' ', {'items': [{'text': 'compilation summary', 'valid': 0}]})
let s:summary = getqflist()
SimpleFinderQuickfix
call feedkeys("\<C-l>", 'xt')
lclose
call assert_equal(s:summary, getloclist(0))
call assert_equal(2, g:result_events)

" A location list is the same source pointed at the window's own list.
call setloclist(win_getid(), [], ' ', {'title': 'locs', 'items': [
      \ {'bufnr': s:bufnr, 'lnum': 2, 'col': 1, 'text': 'bravo loc'}]})
SimpleFinderLoclist
call assert_match('Location list: locs', s:Panel(), 'the location list opens')
call assert_match('bravo loc', s:Panel(), 'its entries are rows')
call feedkeys("\<Esc>", 'xt')

" A filtered round trip keeps the original selection, list context and
" diagnostic metadata, even when moving between the two list types.
let s:context = {'source': 'build', 'nested': {'revision': 23}}
call setqflist([], ' ', {'title': 'compiler', 'context': s:context, 'idx': 2, 'items': [
      \ {'bufnr': s:bufnr, 'lnum': 2, 'text': 'warning A', 'user_data': {'id': 'alpha', 'tags': [{'level': 7}]}},
      \ {'bufnr': s:bufnr, 'lnum': 3, 'text': 'warning B', 'user_data': {'id': 'bravo'}},
      \ {'bufnr': s:bufnr, 'lnum': 1, 'text': 'noise'}]})
let s:expected = deepcopy(getqflist()[0:1])
let s:original_id = getqflist({'id': 0}).id
SimpleFinderQuickfix
let s:live = getqflist({'items': 0, 'context': 0})
let s:live.items[0].user_data.tags[0].level = 88
let s:live.context.nested.revision = 17
call feedkeys("warning\<C-l>", 'xt')
call assert_equal('quickfix', &buftype)
lclose
let s:live.items[0].user_data.tags[0].level = 7
let s:live.context.nested.revision = 23
call assert_equal(s:expected, getloclist(0))
call assert_equal(2, getloclist(0, {'idx': 0}).idx)
call assert_equal(s:context, getloclist(0, {'context': 0}).context)
" Vim shares reference-valued fields across get/set list calls. An edit to
" an exported row must not change the source stack or a resumed snapshot.
let s:loc = getloclist(0, {'items': 0, 'context': 0})
let s:loc.items[0].user_data.tags[0].level = 99
let s:loc.context.nested.revision = 42
call assert_equal(7, getqflist()[0].user_data.tags[0].level)
call assert_equal(23, getqflist({'context': 0}).context.nested.revision)
SimpleFinderResume
call feedkeys("\<C-l>", 'xt')
lclose
call assert_equal(s:expected, getloclist(0))
call assert_equal(23, getloclist(0, {'context': 0}).context.nested.revision)
SimpleFinderLoclist
call feedkeys("\<C-q>", 'xt')
cclose
call assert_equal(s:expected, getqflist())
call assert_equal(s:context, getqflist({'context': 0}).context)
let s:exported = getqflist({'items': 0, 'context': 0})
let s:exported.items[0].user_data.tags[0].level = 31
let s:exported.context.nested.revision = 50
call assert_equal(7, getloclist(0)[0].user_data.tags[0].level)
call assert_equal(23, getloclist(0, {'context': 0}).context.nested.revision)
let s:original = getqflist({'id': s:original_id, 'items': 0, 'context': 0})
call assert_equal(7, s:original.items[0].user_data.tags[0].level)
call assert_equal(23, s:original.context.nested.revision)

" In-place edits change only the tick. Neither a delayed export nor a
" resumed Enter may jump through an obsolete snapshot.
SimpleFinderQuickfix
call setqflist([{'bufnr': s:bufnr, 'lnum': 4, 'text': 'replacement'}], 'r')
let s:events = g:result_events
call feedkeys("\<C-l>\<CR>", 'xt')
call assert_equal('SimpleFinder', bufname())
call assert_match('Source list or window changed', s:Panel())
call assert_equal(s:events, g:result_events)
call feedkeys("\<Esc>", 'xt')

let s:owner = win_getid()
" A resumed location picker cannot export another split's snapshot.
SimpleFinderLoclist
call feedkeys("\<Esc>", 'xt')
split
SimpleFinderResume
call feedkeys("\<C-q>", 'xt')
call assert_equal('SimpleFinder', bufname())
call assert_equal(s:events, g:result_events)
call feedkeys("\<Esc>", 'xt')
let s:other = win_getid()
call assert_notequal(s:other, s:owner)
call win_gotoid(s:owner)
autocmd! User SimpleResultsChanged
autocmd User SimpleResultsChanged call win_gotoid(s:other)
SimpleFinderQuickfix
call feedkeys("\<C-l>", 'xt')
call assert_equal(s:other, win_getid(), 'listener changed focus, do not open an unrelated list')
call assert_equal('replacement', getloclist(s:owner)[0].text)
call assert_equal(s:expected, getloclist(s:other))
autocmd! User SimpleResultsChanged
close

" ----------------------------------------------------------------- resume ---

SimpleFinderMarks
call feedkeys("\<Esc>", 'xt')
SimpleFinderResume
call assert_match('Marks', s:Panel(), 'resume re-opens a picker source')
call feedkeys("\<Esc>", 'xt')

call delete(s:file)

if len(v:errors)
  call writefile(v:errors, s:root .. '/tests/pick-errors.log')
  for s:error in v:errors
    echomsg s:error
  endfor
  cquit
endif
qall!
