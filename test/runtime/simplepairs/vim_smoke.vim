vim9script

set nocompatible nomore
# -u NONE can start with a restrictive 'backspace'. These initial and escaped
# pair checks require the normal cross-insert-boundary setting; dedicated
# restricted/permissive checks below still exercise both policies.
set backspace=indent,eol,start
# 'encoding' follows the locale, so a run under LANG=C would compare latin1
# bytes and quietly skip everything the multibyte assertions below are for.
set encoding=utf-8
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
g:simplepairs_default_mappings = 'invalid'
g:simplepairs_disabled_filetypes = 'invalid'
execute 'source ' .. fnameescape(ROOT .. '/plugin/simplepairs.vim')
assert_equal(1, g:simplepairs_default_mappings)
assert_true(index(g:simplepairs_disabled_filetypes, 'help') >= 0)

new
setlocal filetype=vim
setline(1, '')
cursor(1, 1)
assert_equal("()\<Left>", simplepairs#Open('('))
setline(1, '()')
cursor(1, 2)
assert_equal("\<Right>", simplepairs#Close(')'))
assert_equal("\<BS>\<Del>", simplepairs#Backspace())
assert_equal("\<CR>\<Esc>O", simplepairs#Enter())

setline(1, 'cant')
cursor(1, 4)
assert_equal("'", simplepairs#Open("'"))

# The character on either side of the cursor is a character, not a byte.  Open()
# reads the one behind the cursor out of a fixed-size tail of the line, so a
# multibyte character has to survive that cut: reading the last *byte* instead
# would hand '\k' a UTF-8 continuation byte, which never matches, and an
# apostrophe typed inside naive would be left alone while one typed inside
# naïve got a spurious partner.  Built with nr2char() so the encoding this file
# is read in cannot change what is being tested.
const IDIAERESIS = nr2char(0xef)
const CJK = nr2char(0x8a9e)
setline(1, 'na' .. IDIAERESIS .. 've')
cursor(1, 5)
assert_equal("'", simplepairs#Open("'"))
setline(1, CJK .. CJK)
cursor(1, 4)
assert_equal("'", simplepairs#Open("'"))
# Same again with the multibyte character at the far end of a long prefix, which
# is the case the tail exists for.
setline(1, repeat('a', 5000) .. IDIAERESIS .. 've')
cursor(1, 5003)
assert_equal("'", simplepairs#Open("'"))
# A multibyte character behind the cursor with no keyword character in front of
# it pairs, exactly as an ASCII one does.
setline(1, CJK .. ' x')
cursor(1, 4)
assert_equal("''\<Left>", simplepairs#Open("'"))

# Backslash parity still decides, and it is now read out of the same bounded
# tail: an odd run escapes the quote, an even one does not.
setline(1, 'x\y')
cursor(1, 3)
assert_equal("'", simplepairs#Open("'"))
setline(1, 'x\\y')
cursor(1, 4)
assert_equal("''\<Left>", simplepairs#Open("'"))
# A run longer than the tail has unknown parity.  It fails closed instead of
# inventing a partner: unbounded, a line ending in 8000 backslashes cost 1465
# us on a single keystroke, while a missed partner is safer than a wrong one.
setline(1, repeat('\', 65) .. 'y')
cursor(1, 66)
assert_equal("'", simplepairs#Open("'"))
setline(1, repeat('\', 66) .. 'y')
cursor(1, 67)
assert_equal("'", simplepairs#Open("'"))
setline(1, repeat('\', 63) .. 'y')
cursor(1, 64)
assert_equal("'", simplepairs#Open("'"))

# Keep the opener and the escape sentinel even at opposite ends of a very
# long, multibyte line. A clipped run must never delete the closing byte.
for escapes in [0, 1, 63, 64, 65, 66]
  var prefix = repeat(CJK, 2048) .. repeat('\', escapes)
  var escaped = escapes % 2 == 1 || escapes > 64
  setline(1, prefix .. '()' .. repeat('a', 131072))
  cursor(1, strlen(prefix) + 2)
  assert_equal(escaped ? "\<BS>" : "\<BS>\<Del>", simplepairs#Backspace(), string(escapes))
  assert_equal(escaped ? "\<CR>" : "\<CR>\<Esc>O", simplepairs#Enter(), string(escapes))
  setline(1, prefix .. ')' .. repeat(CJK, 128))
  cursor(1, strlen(prefix) + 1)
  assert_equal(escaped ? ')' : "\<Right>", simplepairs#Close(')'), string(escapes))
  assert_equal(escaped ? '(' : "()\<Left>", simplepairs#Open('('), string(escapes))
endfor

# An apostrophe at the end of a word in prose still pairs, and inside a comment
# it is wrong in every language.  The guard needs a keyword character on BOTH
# sides, so `don't` is handled and `the parsers' desk` is not.  Telling them
# apart needs the syntax group at the cursor, and synstack() measured 15.5 us
# against the 1.85 us the whole of Open() costs on a realistic C buffer -- 8x
# the keystroke, on every quote typed -- so the heuristic is left alone.  This
# pins the behaviour so the next attempt at it is a deliberate change.
setline(1, '# the parsers desk')
cursor(1, 14)
assert_equal("''\<Left>", simplepairs#Open("'"))

b:simplepairs_disable = 1
assert_equal('(', simplepairs#Open('('))
assert_equal("\<CR>", simplepairs#Enter())

# Runtime configuration corruption must not escape from an <expr> mapping.
b:simplepairs_disable = 'invalid'
g:simplepairs_disabled_filetypes = 'invalid'
assert_equal("()\<Left>", simplepairs#Open('('))
setlocal filetype=help
assert_equal('(', simplepairs#Open('('))
setlocal filetype=vim
b:simplepairs_disable = v:true
assert_equal('(', simplepairs#Open('('))
b:simplepairs_disable = 0
g:simplepairs_disabled_filetypes = ['vim', 42]
assert_equal('(', simplepairs#Open('('))
g:simplepairs_disabled_filetypes = []

assert_equal(2, exists(':SimplePairsToggle'))
# The default key goes through a <Plug> target rather than straight at the
# function, so both links of the chain are asserted.  Whether the key is taken
# at all when something is already bound to it is tests/vim_mappings.vim.
assert_equal('<Plug>(simplepairs-open-paren)', maparg('(', 'i'))
assert_match('simplepairs#Open', maparg('<Plug>(simplepairs-open-paren)', 'i'))
silent simplepairs#Health()

# Close() used to skip over a closer that is escaped, so typing ) after \)
# walked past the literal instead of inserting another closer.
setline(1, '\)')
cursor(1, 2)
assert_equal(')', simplepairs#Close(')'))
setline(1, '\\)')
cursor(1, 3)
assert_equal("\<Right>", simplepairs#Close(')'))

# Backspace between an escaped opener and its closer used to eat both, turning
# `\(|)` into `\` instead of deleting only the opener.
setline(1, '\()')
cursor(1, 3)
assert_equal("\<BS>", simplepairs#Backspace())
setline(1, '()')
cursor(1, 2)
assert_equal("\<BS>\<Del>", simplepairs#Backspace())

# Enter inside `\(|)` used to expand as if the opener were a real pair.
setline(1, '\()')
cursor(1, 3)
assert_equal("\<CR>", simplepairs#Enter())
setline(1, '()')
cursor(1, 2)
assert_equal("\<CR>\<Esc>O", simplepairs#Enter())

# A list with no usable strings used to disable nothing: FiletypeDisabled()
# treated [42] as a real list and never fell back, so pairing ran in help.
g:simplepairs_disabled_filetypes = [42]
setlocal filetype=help
assert_equal('(', simplepairs#Open('('))
g:simplepairs_disabled_filetypes = []
setlocal filetype=vim
assert_equal("()\<Left>", simplepairs#Open('('))

# Compound filetypes are dotted, and the disabled list names the parts: help.md
# used to pair because FiletypeDisabled() compared the whole string.
g:simplepairs_disabled_filetypes = ['help']
setlocal filetype=help.md
assert_equal('(', simplepairs#Open('('))
set nomagic
assert_equal('(', simplepairs#Open('('), 'compound filetype under nomagic')
set magic
g:simplepairs_disabled_filetypes = []
setlocal filetype=vim

# Health used to say only "disabled", so paste, readonly, and the buffer
# toggle were indistinguishable from a filetype skip.
setlocal readonly
var health = execute('silent simplepairs#Health()')
assert_match('disabled (readonly)', health)
assert_equal('(', simplepairs#Open('('))
setlocal noreadonly
set paste
health = execute('silent simplepairs#Health()')
assert_match('disabled (paste)', health)
set nopaste
health = execute('silent simplepairs#Health()')
assert_match('buffer: enabled', health)

# Escaped() hardcoded a backslash, so a buffer whose 'quoteescape' is something
# else still paired after that character -- `+` is a legal quoteescape.
setlocal quoteescape=+
setline(1, 'x+y')
cursor(1, 3)
assert_equal("'", simplepairs#Open("'"))
setline(1, 'x+)')
cursor(1, 3)
assert_equal(')', simplepairs#Close(')'))
setlocal quoteescape=\\
setline(1, 'x+y')
cursor(1, 3)
assert_equal("''\<Left>", simplepairs#Open("'"))

# Health used to re-read g:simplepairs_default_mappings, so assigning 0 after
# load reported "no" while the eleven keys were still installed.
g:simplepairs_default_mappings = 0
health = execute('silent simplepairs#Health()')
assert_match('default mappings: yes', health)
assert_equal('<Plug>(simplepairs-open-paren)', maparg('(', 'i'))
g:simplepairs_default_mappings = 1

# Vim filetypes are usually lowercase, but 'filetype' can be set to any case
# and FiletypeDisabled() used ==#, so HELP did not match the default 'help'
# skip and pairing ran in a help buffer.
g:simplepairs_disabled_filetypes = ['help']
setlocal filetype=HELP
assert_equal('(', simplepairs#Open('('))
g:simplepairs_disabled_filetypes = []
setlocal filetype=vim

# Drive real insert mappings: a rejected BS must not leave a trailing Del
# that removes only the closing delimiter.  Include Vim's legacy aliases.
var saved_bs = &backspace
for bs in ['', '0', '1', 'indent,eol']
  &backspace = bs
  setline(1, '()')
  cursor(1, 2)
  feedkeys("i\<BS>\<Esc>", 'xt')
  assert_equal('()', getline(1), 'restricted backspace=' .. bs)
endfor
for bs in ['2', '3', 'indent,eol,start', 'indent,eol,nostop']
  &backspace = bs
  setline(1, '()')
  cursor(1, 2)
  feedkeys("i\<BS>\<Esc>", 'xt')
  assert_equal('', getline(1), 'pair deletion backspace=' .. bs)
endfor
# Conservative fallback still lets Vim delete newly typed text normally.
set backspace=indent,eol
setline(1, '')
cursor(1, 1)
feedkeys("ix\<BS>\<Esc>", 'xt')
assert_equal('', getline(1))
&backspace = saved_bs

if !empty(v:errors)
  writefile(v:errors, ROOT .. '/tests/errors.log')
  cquit
endif
qa!
