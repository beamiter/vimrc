set nocompatible encoding=utf-8 nomore hidden
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
runtime plugin/simplecomment.vim
filetype plugin on
syntax on
let s:real = $SIMPLECOMMENT_TEST_MULTI ==# '1'
let s:dir = tempname()
call assert_false(empty(maparg('<Plug>(simplecomment-selections)', 'n')))
call assert_match('SimpleMulti', execute('SimpleCommentSelections'))
if s:real
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplemulti')
  let g:simplemulti_default_mappings = 0
  runtime plugin/simplemulti.vim
else
  call mkdir(s:dir .. '/autoload', 'p')
  call writefile(['function! simplemulti#SelectionLines() abort',
        \ '  return copy(g:rows)', 'endfunction'], s:dir .. '/autoload/simplemulti.vim')
  execute 'source ' .. fnameescape(s:dir .. '/autoload/simplemulti.vim')
endif

function! s:Select(positions) abort
  if s:real
    call assert_true(simplemulti#SelectRanges(map(copy(a:positions),
          \ {_, p -> {'lnum': p[0], 'col': p[1], 'length': 1}})))
  else
    let g:rows = uniq(sort(map(copy(a:positions), {_, p -> p[0]}), 'n'))
  endif
endfunction

try
  execute 'edit ' .. fnameescape(s:root .. '/tests/fixtures/embedded.html')
  let &l:commentstring = '<!--%s-->'
  let s:original = getline(1, '$')
  let s:points = [[3, 5], [3, 9], [4, 5], [7, 5]]
  call s:Select(s:points)
  let s:pos = getcurpos()[1 : 2]
  call setreg('"', 'keep')
  SimpleCommentSelections
  call assert_equal('    // let x = 1;', getline(3))
  call assert_equal('    // let y = 2;', getline(4))
  call assert_equal(s:original[4 : 5], getline(5, 6))
  call assert_equal('    /* .b { color: red; } */', getline(7))
  call assert_equal('keep', getreg('"'))
  call assert_equal(s:pos, getcurpos()[1 : 2])
  if s:real
    call assert_equal({}, simplemulti#Summary())
  endif
  undo
  call assert_equal(s:original, getline(1, '$'))
  redo
  call s:Select(s:points)
  SimpleCommentSelections
  call assert_equal(s:original, getline(1, '$'), 'mixed-language toggle is reversible')
  call s:Select(s:points)
  let &l:undolevels = &l:undolevels
  3,4SimpleCommentAdd!
  call assert_equal(s:original, getline(1, '$'), 'ambiguous range rejected')
  SimpleCommentAdd!
  call assert_equal('    // let x = 1;', getline(3))
  call assert_equal('    /* .b { color: red; } */', getline(7))
  call s:Select(s:points)
  let s:tick = b:changedtick
  SimpleCommentAdd!
  call assert_equal(s:tick, b:changedtick)
  let &l:undolevels = &l:undolevels
  SimpleCommentRemove!
  call assert_equal(s:original, getline(1, '$'))
  undo
  call assert_equal('    // let x = 1;', getline(3))
  call assert_equal('    /* .b { color: red; } */', getline(7))
  undo
  call assert_equal(s:original, getline(1, '$'), 'all disjoint blocks share one undo')
  call s:Select(s:points)
  setlocal readonly
  SimpleCommentSelections
  setlocal noreadonly
  call assert_equal(s:original, getline(1, '$'))
  if s:real
    call setline(1, 'dirty')
  else
    let g:rows = [3, 4, line('$') + 1]
  endif
  let s:changed = getline(1, '$')
  SimpleCommentSelections
  call assert_equal(s:changed, getline(1, '$'), 'stale or invalid rows cancel the batch')
finally
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
