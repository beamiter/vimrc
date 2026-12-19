" Refine a local snapshot without changing either result history until export.
set nocompatible encoding=utf-8 hidden nomore noswapfile
let s:root = fnamemodify(expand('<sfile>:p'), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_preview = 0
let g:simplefinder_debounce_ms = 150
runtime plugin/simplefinder.vim

function! s:Rows() abort
  return map(getloclist(0), {_, entry -> entry.user_data.id})
endfunction

try
  call setline(1, ['猫x 猫x', 'dog', 'fox'])
  let s:owner = win_getid()
  let s:context = {'source': 'search', 'revision': [7]}
  let s:data = {'line': getline(1), 'matches': [[0, 4], [5, 9]], 'vimrc_grep': v:true}
  let s:rows = []
  for s:n in [1, 2, 3, 4]
    let s:line = max([1, s:n - 1])
    call add(s:rows, {'bufnr': bufnr(), 'lnum': s:line, 'col': 1,
          \ 'end_lnum': s:line, 'end_col': s:line == 1 ? 5 : 4, 'text': getline(s:line),
          \ 'type': s:n < 3 ? 'W' : 'I', 'user_data': extend(deepcopy(s:data), {'id': s:n})})
  endfor
  call setqflist([], ' ', {'title': 'results', 'context': s:context, 'idx': 2, 'items': s:rows})
  let s:fields = {'id': 0, 'changedtick': 0, 'idx': 0, 'items': 0, 'context': 0}
  let s:prior = deepcopy(getqflist(s:fields))
  call setloclist(0, [{'bufnr': bufnr(), 'lnum': 1, 'text': 'keep'}])
  let s:prior_loc = deepcopy(getloclist(0, s:fields))
  let g:events = 0
  autocmd User SimpleResultsChanged let g:events += 1

  " Distinct duplicate rows, immediate filter and bulk mark, then hide one.
  SimpleFinderQuickfix
  call feedkeys("warning\<C-a>\<C-d>\<C-u>", 'xt')
  sleep 200m
  call assert_match('1 hidden .*1 marked .*3 results', getline(1))
  call assert_equal(s:prior, getqflist(s:fields))
  call assert_equal(s:prior_loc, getloclist(s:owner, s:fields))
  call assert_equal(0, g:events)
  call feedkeys("dog\<C-a>\<C-u>\<C-l>", 'xt')
  lclose
  call assert_equal([2, 3], s:Rows())
  call assert_equal(1, getloclist(0, {'idx': 0}).idx)
  call assert_equal(s:prior.items[1:2], getloclist(0))
  call assert_equal(s:context, getloclist(0, {'context': 0}).context)
  call assert_equal(1, g:events)
  let s:exported = getloclist(0)
  let s:exported[0].user_data.matches[0][0] = 99
  call assert_equal(s:prior, getqflist(s:fields))
  silent lolder
  call assert_equal(s:prior_loc, getloclist(0, s:fields))
  silent lnewer

  " A resume starts with no marks or exclusions. Undo restores original
  " mark order even when it differs from the list order.
  SimpleFinderResume
  call feedkeys("\<C-u>\<C-j>\<Tab>\<C-k>\<C-k>\<Tab>\<C-d>\<C-d>", 'xt')
  call assert_match('2 hidden .*1 marked', getline(1))
  call feedkeys("\<C-r>\<C-r>\<C-l>", 'xt')
  lclose
  call assert_equal([2, 1], s:Rows())
  call assert_equal(1, getloclist(0, {'idx': 0}).idx)

  " A second Ctrl-A removes just the matching marks, leaving hidden marks.
  SimpleFinderQuickfix
  call feedkeys("\<C-a>warning\<C-a>\<C-l>", 'xt')
  lclose
  call assert_equal([3, 4], s:Rows())
  let s:loc = deepcopy(getloclist(0, s:fields))
  SimpleFinderLoclist
  call feedkeys("\<C-d>\<C-d>\<C-q>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  call assert_equal(s:prior, getqflist(s:fields))
  call assert_match('2 hidden .*0 results', getline(1))
  call feedkeys("\<C-r>\<C-q>", 'xt')
  cclose
  call assert_equal([s:loc.items[1]], getqflist())
  call assert_equal(s:loc, getloclist(0, s:fields))

  " A concurrent list replacement prevents both further refinement and export.
  SimpleFinderLoclist
  call feedkeys("\<C-d>", 'xt')
  let s:unchanged = deepcopy(getqflist(s:fields))
  call setloclist(s:owner, [{'text': 'replacement'}], 'r')
  call feedkeys("\<C-r>\<C-a>\<C-d>\<C-q>", 'xt')
  call assert_equal('SimpleFinder', bufname())
  call assert_match('1 hidden', getline(1))
  call assert_match('Source list or window changed', getline('$'))
  call assert_equal(s:unchanged, getqflist(s:fields))
  call assert_equal('replacement', getloclist(s:owner)[0].text)
  call feedkeys("\<Esc>", 'xt')

  " Keep result, mark and hidden counts readable in narrow terminal splits.
  let g:simplefinder_panel_width = 24
  call setqflist([], ' ', {'title': repeat('长标题', 20), 'items': s:rows})
  SimpleFinderQuickfix
  call feedkeys("\<C-a>\<C-d>", 'xt')
  call assert_true(strdisplaywidth(getline(1)) <= winwidth(0))
  call assert_match('3  \*3  -1$', getline(1))
  call assert_match('\^D \^R', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  call assert_false(simplefinder#core#IsRunning())
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
