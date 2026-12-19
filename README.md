# SimplePairs

Small Vim9 auto-pairing with smart close, backspace and newline behavior.

The eleven insert-mode keys it maps by default -- `(` `[` `{` `"` `'` `` ` ``
`)` `]` `}` `<BS>` `<CR>` -- are each installed only into a slot that is still
free and whose `<Plug>` target is not already bound, so a key that belongs to
your vimrc or to another plugin is never taken. A completion plugin's `<CR>`
keeps working, and `simplepairs#Enter()` returns a plain `<CR>` while a popup
is visible in any case. `:SimplePairsHealth` lists all eleven keys and says who
holds each one.

Every key has a `<Plug>` target -- `<Plug>(simplepairs-open-paren)`,
`<Plug>(simplepairs-enter)` and so on, defined whether or not the defaults are
installed -- so one key can be moved without giving up the other ten. Set
`g:simplepairs_default_mappings = 0` before loading to install none of them.
`:SimplePairsEnable`, `:SimplePairsDisable` and `:SimplePairsToggle` control
the current buffer.

## Surround existing text

To replace an existing pair on the current line, put the cursor inside
`(text)` and run `:SimplePairsChange ( 【`. The result is `【text】`.
`:SimplePairsUnwrap 【` removes the delimiters. Nested brackets use the
innermost matching pair. Escaped delimiters are skipped. Changing a pair
preserves the cursor on the corresponding character. Repeating the same
pair creates no undo entry.

`:SimplePairsSurround ]` wraps the word under the cursor in square brackets.
Either end or the whole pair works. Omit the argument to press one key, or
press Escape to cancel. Brackets, quotes, backticks, angle brackets and
Chinese punctuation such as `“”` and `【】` are supported.

To quote a list of values, run `:3,12SimplePairsSurround! "`. Each nonblank
line gets its own pair. Leading and trailing spaces and tabs stay outside
the quotes. With no range, `!` wraps each line touched by SimpleMulti once
or just the current line when there are no selections. Map
`<Plug>(simplepairs-surround-lines)` to prompt for a delimiter in Normal
or Visual mode. Prefix that Normal mapping with a count to target that
many lines starting at the cursor, even with active selections.

```vim
nmap <leader>sa <Plug>(simplepairs-surround)
xmap <leader>sa <Plug>(simplepairs-surround)
```

In Visual mode, wrap a character range, a group of lines or each row of a
block. In Normal mode, active SimpleMulti selections take priority over the
word under the cursor. An empty vertical cursor inserts both delimiters.
One undo removes the whole change. No registers or default mappings are used
by this action. Run `make vim-multi` to test with a sibling SimpleMulti checkout.

`g:simplepairs_disabled_filetypes` defaults to help, quickfix, terminal and the
simple* UI buffers. Configuration is type-checked at load and again on each
expression mapping, so a later malformed assignment cannot break insert mode.

Expression mappings inspect only a bounded neighborhood around the cursor, so
pairing remains responsive on minified or generated single-line files.
In Julia buffers, a postfix apostrophe such as `A'`, `A[:, 1]'` or `f(x)'`
does not insert a partner. Character literals such as `x = 'z'` still pair.

If an escape-backslash run exceeds that bound, quote pairing fails closed
instead of guessing its parity and inserting a possibly wrong closing quote.

Paired backspace requires 'backspace' to include start or nostop (legacy 2 or
3). With a restrictive value it delegates to Vim's ordinary backspace, even
for newly typed pairs, so a rejected deletion cannot erase only the closer.
