vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simpleedit.vim

# Ex completion is available even without SimpleFinder. A token must
# remain usable as an exact argument, including its optional backslash.
set ignorecase
assert_equal(['alpha'], getcompletion('SimpleEditUnicode alph', 'cmdline'))
assert_equal(['\beta', '\beth', '\between'], getcompletion('SimpleEditUnicode \bet', 'cmdline'))
assert_equal([], getcompletion('SimpleEditUnicode ALPH', 'cmdline'))
assert_equal(100, len(getcompletion('SimpleEditUnicode ', 'cmdline')))
set noignorecase
feedkeys(":SimpleEditUnicode alph\<Tab>\<CR>", 'xt')
assert_equal('α', getline(1))
feedkeys(":SimpleEditUnicode \\bet\<Tab>\<CR>", 'xt')
assert_equal('βα', getline(1))

# A missing selection provider must never become a single insertion.
SimpleEditUnicode! alpha
assert_equal('βα', getline(1))

setline(1, '中a')
cursor(1, 4)
setreg('"', 'keep')
SimpleEditUnicode alpha
assert_equal('中αa', getline(1))
SimpleEditUnicode \beta
assert_equal('中βαa', getline(1))
assert_equal('keep', getreg('"'))
if $SIMPLEEDIT_TEST_FINDER ==# '1'
  execute 'set runtimepath^=' .. fnameescape(ROOT .. '/../simplefinder')
  runtime plugin/simplefinder.vim
  &l:undolevels = &l:undolevels
  SimpleEditUnicode
  assert_equal('SimpleFinder', bufname())
  feedkeys("alpha\<CR>", 'xt')
  assert_equal('中αβαa', getline(1))
  silent undo
endif
setlocal readonly
SimpleEditUnicode alpha
assert_equal('中βαa', getline(1))

enew!
set nomagic
assert_match('No character', simpleedit#UnicodeInfo())
setline(1, '甲乙')
cursor(1, 4)
&l:undolevels = &l:undolevels
SimpleEditUnicode U+1F680
assert_equal('甲🚀乙', getline(1))
assert_match('U+1F680', execute('SimpleEditUnicodeInfo'))
silent undo
assert_equal('甲乙', getline(1))
cursor(1, 4)
SimpleEditUnicode u+0065 U+0301
assert_equal("甲e\u0301乙", getline(1))
assert_match('U+0065 U+0301', simpleedit#UnicodeInfo())
SimpleEditUnicode U+03B1
assert_true(stridx(simpleedit#UnicodeInfo(), '\alpha') >= 0)
var tick = b:changedtick
var original = bufnr()
for bad in ['U+D800', 'U+0000', 'U+000A', 'U+007F', 'U+009F', 'U+110000',
    'U+0041 U+BAD', 'U+0041 trailing', 'U+ABCD123', 'U+xyz0']
  simpleedit#Unicode(bad)
  assert_equal(original, bufnr())
  assert_equal(tick, b:changedtick)
endfor

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
