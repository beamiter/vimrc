vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
const STATE = {id: 0, nr: 0, idx: 0, changedtick: 0, items: 0}
const TEXT = ['中go 😀go', '北京 北京', "e\u0301 go", 'unused', repeat('z', 500) .. '🌏go']
const FILE = tempname()
writefile(TEXT, FILE)
try
  execute 'edit ' .. fnameescape(FILE)
  vimgrep /go/gj %
  lvimgrep /北京/gj %
finally
  delete(FILE)
endtry
set ignorecase
const BUF = bufnr()
const WIN = win_getid()
const OTHER = bufadd('another-buffer')
const FOREIGN = {bufnr: OTHER, lnum: 1, col: 1, text: 'no end column'}
const QF = getqflist(STATE)
const LL = getloclist(0, STATE)
const START = b:changedtick
@/ = 'preserve'
setreg('"', 'safe')
cursor(3, 5)
const POS = getcurpos()
SimpleMultiSearch 中
const PRIOR = simplemulti#SelectionSnapshot().items
feedkeys("\<Plug>(simplemulti-from-quickfix)", 'xt')
assert_equal(repeat(['go'], 4), simplemulti#SelectionTexts())
assert_equal(1, simplemulti#Summary().primary)
feedkeys("\<Plug>(simplemulti-from-location)", 'xt')
assert_equal(['北京', '北京'], simplemulti#SelectionTexts())
SimpleMultiUndo
assert_equal(repeat(['go'], 4), simplemulti#SelectionTexts())
SimpleMultiUndo
assert_equal(PRIOR, simplemulti#SelectionSnapshot().items)
assert_equal(START, b:changedtick)
assert_equal(WIN, win_getid())
assert_equal(POS, getcurpos())
assert_equal(QF, getqflist(STATE))
assert_equal(LL, getloclist(0, STATE))
assert_equal('preserve', @/)
assert_equal('safe', getreg('"'))

# Project search can put every submatch in one row, use a short preview,
# and return rows from other files. The list's current entry determines
# the primary even when entries are out of file order.
var grep = {bufnr: BUF, lnum: 1, end_lnum: 1, col: 4, end_col: 6,
  text: TEXT[0], user_data: {vimrc_grep: true, line: TEXT[0], matches: [[3, 5], [10, 12]]}}
var more = {bufnr: BUF, lnum: 5, end_lnum: 5, col: 505, end_col: 507,
  text: repeat('z', 500), user_data: {vimrc_grep: true, line: TEXT[4], matches: [[504, 506]]}}
setqflist([], ' ', {items: [FOREIGN, more, grep], idx: 2})
const PROJECT = getqflist(STATE)
SimpleMultiFromQuickfix
assert_equal([1, 5], simplemulti#SelectionLines())
assert_equal(repeat(['go'], 3), simplemulti#SelectionTexts())
assert_equal(3, simplemulti#Summary().primary)
SimpleMultiAll
assert_equal(repeat(['go'], 3), simplemulti#SelectionTexts())
assert_equal(PROJECT, getqflist(STATE))
assert_equal(POS, getcurpos())
&l:undolevels = &l:undolevels
SimpleMultiReplace 新
assert_equal(['中新 😀新', TEXT[1], TEXT[2], TEXT[3], repeat('z', 500) .. '🌏新'], getline(1, '$'))
assert_equal('safe', getreg('"'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(TEXT, getline(1, '$'))
assert_false(bufloaded(OTHER))

# A diagnostic message is unrelated to the bytes at its position. Its
# complete source line and buffer tick must both still agree.
var diag = {bufnr: BUF, lnum: 3, end_lnum: 3, col: 1, end_col: 4, text: 'diagnostic',
  user_data: {vimrc_diagnostic: true, line: TEXT[2], matches: [[0, 3]], tick: b:changedtick}}
setloclist(0, [], ' ', {items: [diag, FOREIGN], idx: 1})
SimpleMultiFromQuickfix!
assert_equal(["e\u0301"], simplemulti#SelectionTexts())
setline(3, TEXT[2])
SimpleMultiSearch 中
var prior = simplemulti#SelectionSnapshot()
assert_false(simplemulti#FromQuickfix(true))
assert_equal(prior, simplemulti#SelectionSnapshot())
diag.user_data.tick = b:changedtick

# Any bad target row rejects the entire import. A truncated project entry
# cannot fall back to its first range, even when the preview is complete.
var native = QF.items[0]
for patch in [{valid: 0}, {vcol: 1}, {end_lnum: 2}, {col: 0}, {end_col: 0}, {end_col: 4},
    {text: '中GO 😀go'}, {pattern: 'go'}, {lnum: 99, end_lnum: 99}, {col: 2},
    {user_data: {vimrc_grep: true, truncated: true}}, {user_data: []},
    {user_data: extendnew(grep.user_data, {line: '中go 😀go!'})},
    {user_data: extendnew(grep.user_data, {vimrc_grep: 1})},
    {user_data: extendnew(grep.user_data, {truncated: true})},
    {user_data: extendnew(grep.user_data, {matches: 'bad'})}]
  setqflist([], ' ', {items: [more, extendnew(native, patch)]})
  assert_false(simplemulti#FromQuickfix(), string(patch))
  assert_equal(prior, simplemulti#SelectionSnapshot(), string(patch))
endfor
for spans in [[], [[3, 4]], [[3, 5], 0], [[3, 5], [5]], [[3, 5], ['6', 7]],
    [[3, 5], [5, 5]], [[3, 5], [-1, 1]], [[3, 5], [5, 20]], [[3, 5], [7, 11]],
    [[3, 5], [4, 6]], [[3, 5], [3, 5]]]
  var invalid = extendnew(grep.user_data, {matches: spans})
  setqflist([], ' ', {items: [more, extendnew(grep, {user_data: invalid})]})
  assert_false(simplemulti#FromQuickfix(), string(spans))
  assert_equal(prior, simplemulti#SelectionSnapshot(), string(spans))
endfor
var split_mark = extendnew(diag, {end_col: 2, user_data: extendnew(diag.user_data, {matches: [[0, 1]]})})
for rows in [[], [FOREIGN], [diag, diag], [diag, split_mark], [split_mark]]
  setloclist(0, [], ' ', {items: rows})
  assert_false(simplemulti#FromQuickfix(true))
  assert_equal(prior, simplemulti#SelectionSnapshot())
endfor
setqflist([], ' ', {items: [more, grep]})
g:simplemulti_max_selections = 2
assert_false(simplemulti#FromQuickfix())
g:simplemulti_max_selections = 1000
setlocal readonly
assert_false(simplemulti#FromQuickfix())
setlocal noreadonly
assert_equal(prior, simplemulti#SelectionSnapshot())
SimpleMultiLines!
SimpleMultiLoclist
assert_false(simplemulti#FromQuickfix(true), 'exported spans require FromLoclist')
assert_true(simplemulti#FromLoclist())
# An edit beyond the displayed preview is still a stale result.
setline(5, repeat('z', 500) .. '🌏no')
SimpleMultiSearch 中
prior = simplemulti#SelectionSnapshot()
assert_false(simplemulti#FromQuickfix())
assert_equal(prior, simplemulti#SelectionSnapshot())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
