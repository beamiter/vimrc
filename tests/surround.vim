set nocompatible encoding=utf-8 hidden nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplepairs_default_mappings = 0
runtime plugin/simplepairs.vim
call assert_false(empty(maparg('<Plug>(simplepairs-surround)', 'n')))
call assert_false(empty(maparg('<Plug>(simplepairs-surround)', 'x')))
call setreg('"', 'preserve')
call setreg('a', 'named')

function! s:Start(lines, row, byte) abort
  enew!
  call setline(1, a:lines)
  let &l:undolevels = &l:undolevels
  call cursor(a:row, a:byte)
endfunction

call s:Start(['中name end'], 1, 6)
SimplePairsSurround )
call assert_equal('中(name) end', getline(1))
undo
call assert_equal('中name end', getline(1))
call cursor(1, 8)
SimplePairsSurround []
call assert_equal('中name end', getline(1), 'space is not the following word')
call cursor(1, 5)
call feedkeys("\<Plug>(simplepairs-surround)\<Esc>", 'xt')
call assert_equal('中name end', getline(1))
SimplePairsDisable
call assert_equal(1, b:simplepairs_disable)
SimplePairsToggle
call assert_false(b:simplepairs_disable)
SimplePairsToggle
SimplePairsSurround (
call assert_equal('中name end', getline(1))
SimplePairsEnable
SimplePairsSurround "
call assert_equal('中"name" end', getline(1))

call s:Start(['中文😀 end'], 1, 7)
call feedkeys("v2h\<Plug>(simplepairs-surround)】", 'xt')
call assert_equal('【中文😀】 end', getline(1))
undo
call assert_equal('中文😀 end', getline(1))
set selection=exclusive
call cursor(1, 1)
call feedkeys("v2l\<Esc>", 'xt')
'<,'>SimplePairsSurround <>
call assert_equal('<中文>😀 end', getline(1))
set selection=inclusive

call s:Start(['ab第一', '  middle', 'ab末尾de'], 1, 3)
call feedkeys("v2j0lll\<Plug>(simplepairs-surround)]", 'xt')
call assert_equal(['ab[第一', '  middle', 'ab末尾]de'], getline(1, '$'))
undo
call assert_equal(['ab第一', '  middle', 'ab末尾de'], getline(1, '$'))

call s:Start(['  abc', '  def', 'end'], 1, 1)
call feedkeys("Vj\<Plug>(simplepairs-surround){", 'xt')
call assert_equal(['  {abc', '  def}', 'end'], getline(1, '$'))
undo
call assert_equal(['  abc', '  def', 'end'], getline(1, '$'))

call s:Start(['abcd', 'x', 'a中z', 'efgh'], 1, 2)
call feedkeys("\<C-v>3jl\<Plug>(simplepairs-surround)(", 'xt')
call assert_equal(['a(bc)d', 'x', 'a(中)z', 'e(fg)h'], getline(1, '$'))
undo
call assert_equal(['abcd', 'x', 'a中z', 'efgh'], getline(1, '$'))

let s:lines = ["\t中文   ", '  abc', '', "\t ", ' 😀 ', 'tail']
call s:Start(s:lines, 1, 2)
1,5SimplePairsSurround! 】
call assert_equal(["\t【中文】   ", '  【abc】', '', "\t ", ' 【😀】 ', 'tail'], getline(1, '$'))
undo
call assert_equal(s:lines, getline(1, '$'))
call cursor(2, 1)
SimplePairsSurround! []
call assert_equal(['  [abc]'], getline(2, 2))
undo
call cursor(5, 2)
call feedkeys("V3k\<Plug>(simplepairs-surround-lines)“", 'xt')
call assert_equal(["\t中文   ", '  “abc”', '', "\t ", ' “😀” ', 'tail'], getline(1, '$'))
undo
call assert_equal(s:lines, getline(1, '$'))
let s:tick = b:changedtick
3,4SimplePairsSurround! ()
call feedkeys("\<Plug>(simplepairs-surround-lines)\<Esc>", 'xt')
call assert_equal(s:tick, b:changedtick)

call cursor(2, 1)
call feedkeys("8\<Plug>(simplepairs-surround-lines)【", 'xt')
call assert_equal(["\t中文   ", '  【abc】', '', "\t ", ' 【😀】 ', '【tail】'], getline(1, '$'))
undo
call assert_equal(s:lines, getline(1, '$'))
set nomagic
call s:Start(['  abc', 'def'], 1, 3)
call feedkeys("Vj\<Plug>(simplepairs-surround)]", 'xt')
call assert_equal(['  [abc', 'def]'], getline(1, '$'))
set magic

if $SIMPLEPAIRS_TEST_MULTI ==# '1'
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplemulti')
  let g:simplemulti_default_mappings = 0
  runtime plugin/simplemulti.vim
  call s:Start(['alpha 中 beta', 'alpha'], 1, 1)
  SimpleMultiAll
  call feedkeys("\<Plug>(simplepairs-surround)“", 'xt')
  call assert_equal(['“alpha” 中 beta', '“alpha”'], getline(1, '$'))
  call assert_equal({}, simplemulti#Summary())
  undo
  call assert_equal(['alpha 中 beta', 'alpha'], getline(1, '$'))
  let s:sparse = ['  alpha alpha', 'skip me', 'alpha 中  ']
  call s:Start(s:sparse, 1, 3)
  SimpleMultiAll
  SimplePairsSurround! ()
  call assert_equal(['  (alpha alpha)', 'skip me', '(alpha 中)  '], getline(1, '$'))
  call assert_equal({}, simplemulti#Summary())
  undo
  call assert_equal(s:sparse, getline(1, '$'))
endif
call assert_equal('preserve', getreg('"'))
call assert_equal('named', getreg('a'))
if !empty(v:errors)
  call writefile(v:errors, '/tmp/simplepairs-surround-errors.log')
  cquit
endif
qa!
