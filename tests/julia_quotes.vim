vim9script

set nocompatible nomore encoding=utf-8
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
execute 'source ' .. fnameescape(ROOT .. '/plugin/simplepairs.vim')

# Real insert mappings, not direct calls to Open(). The continued input catches
# a cursor accidentally left between a generated pair or on the wrong side of
# an existing closer.
new
setlocal filetype=julia
assert_equal('<Plug>(simplepairs-open-single-quote)', maparg("'", 'i'))

def Type(initial: string, keys: string, expected: string, witness: string)
  setline(1, initial)
  cursor(1, 1)
  feedkeys(keys .. "\<Esc>", 'xt')
  assert_equal(expected, getline(1), witness)
enddef

Type('A', "A' * B", "A' * B", 'postfix after a Julia identifier')
Type('A[:, 1]', "A'", "A[:, 1]'", 'postfix after indices')
Type('f(x)', "A'", "f(x)'", 'postfix after argument list')
Type('T{S}', "A'", "T{S}'", 'postfix after a closing brace')
Type('A', "A'' * B", "A'' * B", 'consecutive postfix operators')
Type(nr2char(0x03B1), "A'", nr2char(0x03B1) .. "'", 'Unicode Julia identifier')
Type(repeat('x', 4096) .. nr2char(0x8A9E), "A'", repeat('x', 4096) .. nr2char(0x8A9E) .. "'",
  'multibyte end of a long bounded prefix')
Type('x = ', "A'", "x = ''", 'character-literal opener still creates a closer')
Type('x = ', "A'z' + y", "x = 'z' + y", 'existing character closer wins and advances')
Type('x = ', "A'\\n' + y", "x = '\\n' + y", 'escaped newline literal keeps closer')
Type("x = '\\", "A'", "x = '\\'", 'escaped apostrophe stays single')
Type('a + ', "A'z'", "a + 'z'", 'character literal after an operator')
Type('f(', "A'z'", "f('z'", 'character literal after an opening parenthesis')
Type('A', "A'\<BS>", 'A', 'plain postfix backspace removes only the typed apostrophe')
# Julia admits ! after the first identifier character even when Vim does
# not classify ! as a keyword. Bare logical negation is not an operand.
setlocal iskeyword&
var normal_keyword = &l:iskeyword
for kws in [normal_keyword, normal_keyword .. ',33']
  &l:iskeyword = kws
  # Julia permits these punctuation marks after the identifier's first
  # character, even though Vim's default keyword class excludes them.
  for codepoint in [0x2032, 0x2033, 0x2034, 0x2035, 0x2036, 0x2037, 0x2057]
    var prime = nr2char(codepoint)
    Type('A' .. prime, "A' * B", 'A' .. prime .. "' * B", 'postfix after Julia prime suffix')
    Type('α!' .. prime .. '!', "A' * B", 'α!' .. prime .. "!' * B", 'postfix after mixed Julia suffix')
    Type('A' .. prime, "A'' * B", 'A' .. prime .. "'' * B", 'consecutive postfix operators after a prime')
    Type(prime, "A'z' + y", prime .. "'z' + y", 'bare prime is not an identifier')
    Type('A ' .. prime, "A'", 'A ' .. prime .. "''", 'whitespace blocks the prime suffix')
  endfor
  Type('A!', "A' * B", "A!' * B", 'postfix after bang-suffixed Julia identifier')
  Type('α!', "A'", "α!'", 'postfix after Unicode bang-suffixed identifier')
  Type('A!!', "A'' * B", "A!!'' * B", 'consecutive postfix operators after bangs')
  Type('A!', "A'\<BS>", 'A!', 'postfix backspace removes exactly one apostrophe')
  Type('x != ', "A'z' + y", "x != 'z' + y", 'character literal after comparison')
  Type('!', "A'", "!''", 'bare unary bang allows opening a pair')
  Type('A !', "A'", "A !''", 'space blocks the bang identifier suffix')
  Type('!', "A'z' + y", "!'z' + y", 'character literal after bare unary bang')
  Type('A !', "A'z' + y", "A !'z' + y", 'do not scan across whitespace for bang operand')
endfor
&l:iskeyword = normal_keyword
set nomagic
Type('A[:, 1]', "A'", "A[:, 1]'", 'Julia postfix probe does not depend on magic')
set magic

# Outside Julia, leave the pre-existing prose/quote policy alone.
setlocal filetype=vim
Type('A', "A'", "A''", 'non-Julia word ending still pairs')
Type('A′', "A'", "A′''", 'non-Julia prime ending still pairs')
Type('f(x)', "A'", "f(x)''", 'non-Julia closing delimiter still pairs')
Type('cant ', "3la'", "cant'' ", 'non-Julia boundary control')
Type('cant', "2li'", "ca'nt", 'in-word non-Julia apostrophe remains literal')

if !empty(v:errors)
  writefile(v:errors, ROOT .. '/tests/errors.log')
  cquit
endif
qa!
