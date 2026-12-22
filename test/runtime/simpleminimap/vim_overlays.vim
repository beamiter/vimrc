" The overlay provider registry and the projections built on it.
"
" Before this existed the minimap could only show what some *other* plugin had
" already turned into a Vim sign, so a :grep result set, the location list,
" marks and a :diffthis session were all invisible.  Each projection here is
" asserted through the same public surface a third-party provider uses.
set nocompatible
set nomore
set shortmess+=I

let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
call delete(s:root .. '/tests/vim-errors.log')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simpleminimap_daemon_path = s:root .. '/tests/mock_daemon.py'
let g:simpleminimap_debounce = 0
let g:simpleminimap_width = 12
let g:simpleminimap_set_default_mapping = 0
runtime plugin/simpleminimap.vim

" 200 lines over a small minimap, so a row covers a wide band and the
" line -> row projection is doing real work rather than the identity.
let s:file = s:root .. '/tests/vim-overlay-source.txt'
call writefile(map(range(1, 200), 'printf("line %03d has some content", v:val)'), s:file)
execute 'edit' fnameescape(s:file)
let s:source_winid = win_getid()
let s:source_bufnr = bufnr()
call assert_false(simpleminimap#CanMoveMarker())
call assert_false(simpleminimap#DebugStatus().backend_running)
SimpleMinimapOpen

function! s:Session() abort
  let state = simpleminimap#DebugStatus()
  return len(state.sessions) == 1 ? values(state.sessions)[0] : {}
endfunction

let s:attempt = 0
while empty(get(s:Session(), 'rows', [])) && s:attempt < 150
  sleep 20m
  let s:attempt += 1
endwhile
call assert_true(!empty(get(s:Session(), 'rows', [])), 'the minimap rendered')

let s:rows = s:Session().rows
function! s:RowFor(lnum) abort
  let index = 0
  for row in s:rows
    let index += 1
    if a:lnum >= row.start && a:lnum <= row.end
      return index
    endif
  endfor
  return 0
endfunction

" ---------------------------------------------------------------------------
" The optional selection overlay is empty without a provider.
" ---------------------------------------------------------------------------
call assert_equal(['signs', 'search', 'selections'], g:simpleminimap_overlays)
call assert_true(simpleminimap#OverlayEnabled('signs'))
call assert_true(simpleminimap#OverlayEnabled('search'))
call assert_false(simpleminimap#OverlayEnabled('quickfix'))
for s:name in ['signs', 'selections', 'quickfix', 'loclist', 'marks', 'diff', 'search']
  call assert_true(index(simpleminimap#OverlayNames(), s:name) >= 0,
        \ s:name .. ' is a known overlay')
endfor

" A quickfix list that names this buffer is invisible while 'quickfix' is not
" in g:simpleminimap_overlays -- that is what makes the option meaningful.
call setqflist([{'bufnr': s:source_bufnr, 'lnum': 20, 'type': 'E', 'text': 'boom'}])
call simpleminimap#OnOverlaysChanged()
call assert_equal([], s:Session().sign_rows,
      \ 'an overlay that is not enabled projects nothing')

" Selection bursts share one repaint. A warning on the same row wins, and
" asynchronous clearing restores the still-live selection underneath.
let s:tmp = tempname()
call mkdir(s:tmp .. '/autoload', 'p')
call writefile(['function! simplemulti#SelectionLines(buf) abort',
      \ '  call add(g:selection_calls, a:buf)',
      \ '  return g:selection_lines', 'endfunction'], s:tmp .. '/autoload/simplemulti.vim')
execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplemulti.vim')
call delete(s:tmp, 'rf')
let g:selection_calls = []
let g:selection_lines = [20, 120, 120]
call win_gotoid(s:source_winid)
for s:i in range(8)
  doautocmd User SimpleMultiChanged
endfor
sleep 55m
call assert_equal([s:source_bufnr], g:selection_calls)
call assert_equal([s:RowFor(20), s:RowFor(120)], s:Session().sign_rows)
call assert_equal('selection', s:Session().sign_categories[string(s:RowFor(20))])
call sign_define('SimpleCCWarn', {'text': 'W'})
call sign_place(1, 'selections', 'SimpleCCWarn', s:source_bufnr, {'lnum': 20})
doautocmd User SimpleCCDiagnosticsChanged
sleep 55m
call assert_equal('warning', s:Session().sign_categories[string(s:RowFor(20))])
call cursor(1, 1)
SimpleMinimapNextMarker selections
call assert_equal(20, line('.'), 'a filter reaches selections masked by a warning')
SimpleMinimapNextMarker selections
call assert_equal(120, line('.'))
SimpleMinimapPrevMarker signs
call assert_equal(20, line('.'))
call sign_unplace('selections')
doautocmd User SimpleCCDiagnosticsChanged
sleep 55m
call assert_equal('selection', s:Session().sign_categories[string(s:RowFor(20))])
let g:selection_lines = []
doautocmd User SimpleMultiChanged
sleep 55m
call assert_equal([], s:Session().sign_rows)

" ---------------------------------------------------------------------------
" quickfix
" ---------------------------------------------------------------------------
call assert_equal(['quickfix'], getcompletion('SimpleMinimapOverlay qui', 'cmdline'))
SimpleMinimapOverlay quickfix
call assert_true(simpleminimap#OverlayEnabled('quickfix'))
SimpleMinimapOverlay quickfix
call assert_false(simpleminimap#OverlayEnabled('quickfix'))
SimpleMinimapOverlay unknown
call assert_false(simpleminimap#OverlayEnabled('unknown'))
SimpleMinimapOverlay search
call assert_false(simpleminimap#OverlayEnabled('search'))
SimpleMinimapOverlay search
call assert_true(simpleminimap#OverlayEnabled('search'))
let g:simpleminimap_overlays = ['signs', 'search', 'quickfix']
call setqflist([
      \ {'bufnr': s:source_bufnr, 'lnum': 20, 'type': 'E', 'text': 'error'},
      \ {'bufnr': s:source_bufnr, 'lnum': 120, 'type': 'W', 'text': 'warning'},
      \ {'bufnr': s:source_bufnr, 'lnum': 160, 'type': 'I', 'text': 'info'},
      \ {'bufnr': s:source_bufnr, 'lnum': 0, 'type': 'E', 'text': 'no line'},
      \ {'filename': '/nowhere/else.txt', 'lnum': 3, 'type': 'E', 'text': 'other file'},
      \ ])
call simpleminimap#OnOverlaysChanged()
let s:session = s:Session()
call assert_equal(sort([s:RowFor(20), s:RowFor(120), s:RowFor(160)], 'n'),
      \ s:session.sign_rows, 'quickfix entries project onto their own rows')
call assert_equal('error', s:session.sign_categories[string(s:RowFor(20))])
call assert_equal('warning', s:session.sign_categories[string(s:RowFor(120))])
call assert_equal('info', s:session.sign_categories[string(s:RowFor(160))])
call assert_true(len(s:session.sign_matches) > 0, 'the rows are actually highlighted')

" Navigation follows the strongest marker's exact source line in each band,
" independent of the list's selected index. Never move a cursor in a
" different window, change search state or consume a quickfix entry.
let s:qf_state = getqflist({'id': 0, 'idx': 0, 'changedtick': 0})
let s:search_state = [@/, v:hlsearch]
call assert_true(simpleminimap#CanMoveMarker())
call cursor(1, 1)
set nowrapscan
call assert_equal(['quickfix'], getcompletion('SimpleMinimapNextMarker qui', 'cmdline'))
2SimpleMinimapNextMarker quickfix
call assert_equal(120, line('.'))
SimpleMinimapPrevMarker
call assert_equal(20, line('.'))
SimpleMinimapPrevMarker
call assert_equal(20, line('.'), 'nowrapscan stops at the first band')
set wrapscan
SimpleMinimapPrevMarker
call assert_equal(160, line('.'))
call feedkeys("2\<Plug>(simpleminimap-next-marker)", 'xt')
call assert_equal(120, line('.'), 'count on <Plug> wraps by visible bands')
SimpleMinimapNextMarker loclist
call assert_equal(120, line('.'), 'disabled overlay does not fall back to all')
call assert_equal(s:qf_state, getqflist({'id': 0, 'idx': 0, 'changedtick': 0}))
call assert_equal(s:search_state, [@/, v:hlsearch])
call assert_equal(s:session.result_cache.quickfix.scans, s:Session().result_cache.quickfix.scans)
SimpleMinimapFocus
call assert_true(simpleminimap#CanMoveMarker())
call cursor(1, 1)
SimpleMinimapNextMarker
call assert_equal(s:RowFor(20), line('.'))
call assert_equal(s:session.winid, win_getid())
call assert_equal(120, getcurpos(s:source_winid)[1])
call win_gotoid(s:source_winid)

" An entry in another file, and one with no line number, are not projected.
call assert_equal(3, len(s:session.sign_rows))

" Project a multiline entry over bands without flattening it to source lines.
" A stale start after EOF must not paint a misleading error on the last row.
call setqflist([
      \ {'bufnr': s:source_bufnr, 'lnum': 20, 'end_lnum': 80, 'type': 'W'},
      \ {'bufnr': s:source_bufnr, 'lnum': 50, 'type': 'E'},
      \ {'bufnr': s:source_bufnr, 'lnum': 300, 'type': 'E'}])
call simpleminimap#OnOverlaysChanged()
call assert_equal(range(s:RowFor(20), s:RowFor(80)), s:Session().sign_rows)
call assert_equal('error', s:Session().sign_categories[string(s:RowFor(50))])
call assert_equal('warning', s:Session().sign_categories[string(s:RowFor(80))])
call cursor(1, 1)
SimpleMinimapNextMarker quickfix
call assert_equal(20, line('.'))
call cursor(39, 1)
SimpleMinimapNextMarker quickfix
call assert_true(line('.') > 39 && line('.') <= 50)

" ---------------------------------------------------------------------------
" location list: per window, and distinct from the quickfix list
" ---------------------------------------------------------------------------
call setqflist([])
let g:simpleminimap_overlays = ['loclist']
call setloclist(s:source_winid, [
      \ {'bufnr': s:source_bufnr, 'lnum': 90, 'type': 'W', 'text': 'loc'}])
call simpleminimap#OnOverlaysChanged()
call assert_equal([s:RowFor(90)], s:Session().sign_rows,
      \ 'the location list of the tracked window projects')
call assert_equal('warning', s:Session().sign_categories[string(s:RowFor(90))])
call cursor(1, 1)
SimpleMinimapNextMarker loclist
call assert_equal(90, line('.'))
let s:prior_scans = s:Session().result_cache.loclist.scans
call simpleminimap#OnOverlaysChanged()
call assert_equal(s:prior_scans, s:Session().result_cache.loclist.scans)
call setloclist(s:source_winid, [])
doautocmd User SimpleResultsChanged
sleep 55m
call assert_equal([], s:Session().sign_rows, 'location-only overlay responds to list changes')

" ---------------------------------------------------------------------------
" marks: only the ones a user sets on purpose
" ---------------------------------------------------------------------------
let g:simpleminimap_overlays = ['marks']
call win_gotoid(s:source_winid)
execute 'normal! 45Gma'
execute 'normal! 199G'
call simpleminimap#OnOverlaysChanged()
call assert_equal([s:RowFor(45)], s:Session().sign_rows,
      \ "'a projects; the automatic marks moved by that motion do not")
call assert_equal('mark', s:Session().sign_categories[string(s:RowFor(45))])
delmarks a

" ---------------------------------------------------------------------------
" A third-party provider is a function, and severity still resolves per row.
" ---------------------------------------------------------------------------
function! TestOverlay(context) abort
  call add(g:test_overlay_calls, a:context.bufnr)
  return [v:null, {'lnum': 'bad'}, {'lnum': 45, 'category': 'error'},
        \ {'lnum': 46, 'category': 'not-a-real-category'},
        \ {'lnum': 190, 'category': [], 'end_lnum': 999999999}]
endfunction

let g:test_overlay_calls = []
call simpleminimap#RegisterOverlay('test', function('TestOverlay'))
let g:simpleminimap_overlays = ['marks', 'test']
call win_gotoid(s:source_winid)
execute 'normal! 45Gma'
call simpleminimap#OnOverlaysChanged()
call assert_equal([s:source_bufnr], g:test_overlay_calls,
      \ 'the provider is handed the source buffer')
call assert_equal('error', s:Session().sign_categories[string(s:RowFor(45))],
      \ 'an error outranks a mark on the same row')
call assert_equal('other', s:Session().sign_categories[string(s:RowFor(46))],
      \ 'an unknown category degrades to other instead of throwing')
call assert_equal('other', s:Session().sign_categories[string(s:RowFor(200))])
delmarks a

" A provider that throws is logged and skipped: it must not be able to break
" the redraw that called it, nor stop the providers after it.
function! BrokenOverlay(context) abort
  throw 'overlay exploded'
endfunction
call simpleminimap#RegisterOverlay('broken', function('BrokenOverlay'))
let g:simpleminimap_overlays = ['broken', 'test']
call simpleminimap#OnOverlaysChanged()
call assert_equal('error', s:Session().sign_categories[string(s:RowFor(45))],
      \ 'a throwing provider does not take the working ones down with it')

" ---------------------------------------------------------------------------
" diff
" ---------------------------------------------------------------------------
if has('diff')
  let g:simpleminimap_overlays = ['diff']
  let s:other = s:root .. '/tests/vim-overlay-other.txt'
  " Same file with one line changed near the end, so the hunk lands on a row
  " far from the first one and cannot be confused with "everything differs".
  let s:lines = map(range(1, 200), 'printf("line %03d has some content", v:val)')
  let s:lines[179] = 'CHANGED'
  call writefile(s:lines, s:other)

  call win_gotoid(s:source_winid)
  diffthis
  execute 'rightbelow split' fnameescape(s:other)
  diffthis
  call win_gotoid(s:source_winid)
  call simpleminimap#OnOverlaysChanged()
  let s:diff_rows = s:Session().sign_rows
  call assert_true(index(s:diff_rows, s:RowFor(180)) >= 0,
        \ 'the changed line lands on its own minimap row')
  call assert_equal('change', s:Session().sign_categories[string(s:RowFor(180))])
  call assert_true(len(s:diff_rows) < len(s:rows),
        \ 'an unchanged file is not painted end to end')

  diffoff!
  call win_gotoid(s:source_winid)
  execute 'bwipeout!' bufnr(s:other)
  call delete(s:other)

  " Out of diff mode the overlay costs nothing and shows nothing.
  call simpleminimap#OnOverlaysChanged()
  call assert_equal([], s:Session().sign_rows,
        \ 'the diff overlay is inert outside diff mode')
endif

" Refresh programmatic list changes as one batch. A selection or diagnostic
" update must not walk thousands of unrelated result rows a second time.
call win_gotoid(s:source_winid)
let g:simpleminimap_overlays = ['quickfix', 'signs']
let s:item = {'bufnr': s:source_bufnr, 'lnum': 20, 'type': 'E', 'text': 'private log text'}
call setqflist(repeat([s:item], 2000))
let s:prior_scans = s:Session().result_cache.quickfix.scans
for s:i in range(8)
  doautocmd User SimpleResultsChanged
endfor
sleep 70m
call assert_equal([s:RowFor(20)], s:Session().sign_rows)
let s:cache = s:Session().result_cache.quickfix
call assert_equal(s:prior_scans + 1, s:cache.scans)
call assert_equal(1, len(s:cache.entries))
call assert_notmatch('private log text', string(s:cache))
let s:highlights = s:Session().sign_matches
call simpleminimap#OnSignsChanged(s:source_bufnr)
call assert_equal(s:cache.scans, s:Session().result_cache.quickfix.scans)
call assert_equal(s:highlights, s:Session().sign_matches, 'unchanged bands keep their highlights')
call matchdelete(s:highlights[0], s:Session().winid)
call simpleminimap#OnOverlaysChanged()
call assert_notequal(s:highlights, s:Session().sign_matches, 'a cleared match is restored')
let s:weak = extend(copy(s:item), {'type': 'W'})
let s:range = extend(copy(s:weak), {'end_lnum': 80})
call setqflist([s:weak, s:weak, s:range, s:item, s:item])
call simpleminimap#OnOverlaysChanged()
call assert_equal('error', s:Session().sign_categories[string(s:RowFor(20))])
call assert_equal('warning', s:Session().sign_categories[string(s:RowFor(80))])
call setqflist([extend(copy(s:item), {'lnum': 60})])
call simpleminimap#OnOverlaysChanged()
call assert_equal([s:RowFor(60)], s:Session().sign_rows, 'different list with the same tick')
call setqflist([extend(copy(s:item), {'lnum': 100})], 'r')
call cursor(1, 1)
SimpleMinimapNextMarker quickfix
call assert_equal(100, line('.'), 'read fresh positions before a provider redraw')
call simpleminimap#OnOverlaysChanged()
call assert_equal([s:RowFor(100)], s:Session().sign_rows, 'same list, new tick')
call append(1, repeat(['inserted'], 20))
call assert_false(simpleminimap#CanMoveMarker(), 'stale source')
call cursor(1, 1)
SimpleMinimapNextMarker quickfix
call assert_equal(1, line('.'), 'a stale map cannot navigate')
call simpleminimap#OnOverlaysChanged()
call assert_equal([s:RowFor(120)], s:Session().sign_rows, 'Vim moved the item after a source edit')
setlocal nomodified
let g:simpleminimap_overlays = ['signs', 'search']
SimpleMinimapClose
call simpleminimap#Stop()
call delete(s:file)

if len(v:errors)
  call writefile(v:errors, s:root .. '/tests/vim-errors.log')
  cquit
endif
qall!
