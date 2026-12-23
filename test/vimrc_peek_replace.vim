vim9script

set hidden nomore
const TMP = tempname()
const ROOT = TMP .. '/项目 [a]'
const SOURCE = ROOT .. '/a.py'
const PEER = ROOT .. '/b [2] #%.py'
const OTHER = ROOT .. '/c.py'
const WORD = 'foo'
const ORIGINAL = ["😀e\u0301 foo foo foo", 'skip foo', 'local foo']
const SAVED = ['before', 'unchanged']
const SECOND = ['中文 foo + foo', 'another foo']
mkdir(ROOT .. '/.git', 'p')
writefile(SAVED, SOURCE)
writefile(SECOND, PEER)
writefile(['foo'], OTHER)
execute 'edit ' .. fnameescape(SOURCE)
setline(1, ORIGINAL)
cursor(1, 3)
const BUF = bufnr()
const WIN = win_getid()
const POS = getcurpos()
setqflist([{bufnr: BUF, lnum: 2, text: 'existing'}])
setloclist(0, [{bufnr: BUF, lnum: 1, text: 'previous'}])
const FIELDS = {id: 0, changedtick: 0}
const QF = getqflist(FIELDS)
const LOC = getloclist(0, FIELDS)
@/ = 'untouched'
setreg('"', 'unchanged')
var results: list<dict<any>> = []

def Lookup(word: string = WORD): list<dict<any>>
  g:VimrcPeekTextRequest(word, ROOT, (result) => add(results, result))
  for i in range(500)
    if !empty(results)
      var result = remove(results, 0)
      assert_false(result.limited)
      assert_equal('', result.message)
      return result.rows
    endif
    sleep 10m
  endfor
  throw 'timed out waiting for Peek results'
enddef

def Intact()
  assert_equal(WIN, win_getid())
  assert_equal(BUF, bufnr())
  assert_equal(ORIGINAL, getline(1, '$'))
  assert_true(&modified)
  assert_equal(SAVED, readfile(SOURCE))
  assert_equal(SECOND, readfile(PEER))
  assert_equal(['foo'], readfile(OTHER))
  assert_equal(QF, getqflist(FIELDS))
  assert_equal(LOC, getloclist(0, FIELDS))
  assert_equal('untouched', @/)
  assert_equal('unchanged', getreg('"'))
enddef

def Reject(rows: list<dict<any>>, word: string = WORD)
  assert_false(g:VimrcReplaceFromPeek(ROOT, word, 'other', rows))
  assert_false(g:VimrcReplaceActive())
  assert_equal(1, winnr('$'))
  assert_equal(BUF, bufnr())
enddef

# Only the second of three matches in the first line and the second
# occurrence in the unopened peer may change. The third file is excluded.
var all = Lookup()
assert_equal(9, len(all))
assert_equal(0, all[6].buf)
assert_equal(BUF, all[1].buf)
var hits = [all[6], all[1], all[4]]
assert_true(g:VimrcReplaceFromPeek(ROOT, WORD, 'new', hits))
assert_equal('vimrcreplace', &filetype)
assert_equal('done', b:vimrc_replace_phase)
assert_match('筛选结果.*3/3 处.*2/2 文件', getline(1))
assert_equal("           + 😀e\u0301 foo new foo", getline(6))
assert_equal('           + 中文 foo + new', getline(11))
assert_equal(0, len(filter(getbufinfo(), (_, info) => info.name ==# PEER)))
assert_equal(0, len(filter(getbufinfo(), (_, info) => info.name ==# OTHER)))

# Neither mutating the original list nor refreshing or editing the proposed
# literal may introduce matches. The line we unchecked stays unchecked.
add(hits, all[0])
feedkeys("jxre\<C-U>改&~\<CR>", 'xt')
assert_match('2/3 处.*2/2 文件', getline(1))
assert_match('^\[ \]', getline(7))
assert_equal("           + 😀e\u0301 foo 改&~ foo", getline(6))
assert_equal('           + 中文 foo + 改&~', getline(11))
feedkeys('a', 'xt')
assert_equal(POS, getcurpos())
assert_equal(["😀e\u0301 foo 改&~ foo", 'skip foo', 'local foo'], getline(1, '$'))
const PEER_BUF = filter(getbufinfo(), (_, info) => info.name ==# PEER)[0].bufnr
assert_equal(['中文 foo + 改&~', 'another foo'], getbufline(PEER_BUF, 1, '$'))
assert_true(getbufvar(PEER_BUF, '&modified'))
assert_equal(SECOND, readfile(PEER))
assert_equal(SAVED, readfile(SOURCE))
assert_true(g:VimrcCanUndoReplacements(ROOT))
VimrcReplaceUndo
assert_false(getbufvar(PEER_BUF, '&modified'))
assert_equal(SECOND, getbufline(PEER_BUF, 1, '$'))
Intact()

# The initial snapshot cannot be reused after a replacement and undo.
Reject([all[1]])
all = Lookup()
Reject([])
Reject([all[1], all[1]])
Reject([all[1]], 'bar')
Reject([extend(copy(all[0]), {character: 1, end_character: 4})])
Reject([extend(copy(all[0]), {character: 0, end_character: 3})])
Reject([extend(copy(all[0]), {end_character: all[0].end_character + 1})])
Reject([extend(copy(all[0]), {line_hash: repeat('0', 64)})])
Reject([extend(copy(all[0]), {tick: -1})])
Reject([extend(copy(all[0]), {path: ROOT .. '/../outside.txt'})])
Reject([{path: SOURCE, lnum: 1, character: 0}])
assert_false(g:VimrcReplaceFromPeek(TMP, WORD, 'new', [all[0]]))
assert_false(g:VimrcReplaceFromPeek(ROOT, WORD, "new\nline", [all[0]]))
assert_false(g:VimrcReplaceFromPeek(ROOT, WORD, WORD, [all[0]]))
assert_false(g:VimrcReplaceFromPeek(ROOT, WORD, repeat('界', 171), [all[0]]))
assert_false(g:VimrcReplaceFromPeek(ROOT, WORD, "\n\u0301", [all[0]]))
setlocal readonly
Reject([all[0]])
setlocal noreadonly
setbufvar(PEER_BUF, '&modifiable', false)
Reject([all[0], all[6]])
setbufvar(PEER_BUF, '&modifiable', true)
Intact()

# A refused handoff keeps the picker available. On success the split takes
# focus and cancels any in-flight search. Deletion is an explicit empty value.
assert_true(g:JVidePeek(WORD))
Reject([all[0], all[0]])
assert_equal(1, len(popup_list()))
assert_true(g:VimrcReplaceFromPeek(ROOT, WORD, '', [all[2], all[0]]))
assert_equal([], popup_list())
assert_match('2/2 处.*1/1 文件', getline(1))
assert_equal("           + 😀e\u0301  foo ", getline(6))
feedkeys('a', 'xt')
assert_equal("😀e\u0301  foo ", getline(1))
VimrcReplaceUndo
Intact()

# Exercise the real popup filter. Keep only the middle occurrence in a
# three-match line. A failed confirmation must not dismiss the input.
JVidePeek foo
for i in range(500)
  var menu = get(popup_list(), 0, 0)
  if menu > 0 && get(getbufline(winbufnr(menu), 1), 0, '') =~# '1/9'
    break
  endif
  sleep 10m
endfor
feedkeys("a.py:1:\<C-X>\<End>\<C-X>\<C-E>foo\<CR>", 'xt')
assert_equal(BUF, bufnr())
assert_equal(1, len(popup_list()))
assert_false(g:VimrcReplaceActive())
const CARD = winbufnr(popup_list()[0])
assert_match('不同的单行', getbufline(CARD, 2)[0])
feedkeys("\<C-U>" .. repeat('界', 171) .. "\<CR>", 'xt')
assert_false(g:VimrcReplaceActive())
assert_match('超过 512 字节', getbufline(CARD, 2)[0])
setlocal readonly
feedkeys("\<C-U>total\<CR>", 'xt')
assert_false(g:VimrcReplaceActive())
assert_match('可编辑', getbufline(CARD, 2)[0])
assert_match('total', getbufline(CARD, 1)[0])
setlocal noreadonly
feedkeys("\<CR>", 'xt')
assert_equal('vimrcreplace', &filetype)
assert_equal([], popup_list())
assert_match('1/1 处.*1/1 文件', getline(1))
assert_equal("           + 😀e\u0301 foo total foo", getline(6))
feedkeys('a', 'xt')
assert_equal("😀e\u0301 foo total foo", getline(1))
VimrcReplaceUndo
Intact()

# A newly edited buffer invalidates the complete operation. Refresh must not
# scan the project and silently pick up other, previously unselected matches.
all = Lookup()
assert_true(g:VimrcReplaceFromPeek(ROOT, WORD, 'new', [all[0], all[6]]))
setbufvar(PEER_BUF, 'simpleremote_workspace_id', 1)
feedkeys('a', 'xt')
assert_equal('vimrcreplace', &filetype)
assert_equal(ORIGINAL, getbufline(BUF, 1, '$'))
setbufvar(PEER_BUF, 'simpleremote_workspace_id', 0)
setbufline(BUF, 2, 'edited foo')
feedkeys('ra', 'xt')
assert_equal('vimrcreplace', &filetype)
assert_match('2/2 处', getline(1))
assert_equal(SECOND, getbufline(PEER_BUF, 1, '$'))
feedkeys('q', 'xt')
assert_equal('edited foo', getline(2))
setline(2, ORIGINAL[1])
Intact()

# Even if an external writer keeps the same size and timestamp, a dirty
# buffer is no excuse to ignore a disk change during the review.
all = Lookup()
assert_true(g:VimrcReplaceFromPeek(ROOT, WORD, 'new', [all[1], all[6]]))
writefile(['BEFORE', 'unchanged'], SOURCE)
feedkeys("re\<C-U>change\<CR>a", 'xt')
assert_equal('vimrcreplace', &filetype)
assert_match('foo new foo', getline(6))
assert_equal(SECOND, getbufline(PEER_BUF, 1, '$'))
feedkeys('q', 'xt')
writefile(SAVED, SOURCE)
Intact()

# Viewing an unopened match must never write the dirty source. A newly
# loaded, unchanged buffer can still participate when refreshing the review.
all = Lookup()
set nohidden autowriteall
assert_true(g:VimrcReplaceFromPeek(ROOT, WORD, 'new', [all[1], all[-1]]))
feedkeys("]f\<CR>", 'xt')
assert_equal(OTHER, expand('%:p'))
assert_true(getbufvar(BUF, '&modified'))
assert_equal(SAVED, readfile(SOURCE))
VimrcReplacePreview
feedkeys('r', 'xt')
assert_match('2/2 处', getline(1))
feedkeys('q', 'xt')
set hidden noautowriteall noautowrite
execute 'bwipeout ' .. bufnr(OTHER)
execute 'buffer ' .. BUF
Intact()

# A disk-only result is bound to the whole source line, not just its
# displayed snippet or the literal text at the byte offset.
writefile(['foo old'], OTHER)
all = Lookup()
writefile(['foo new'], OTHER)
Reject([all[-1]])
writefile(['foo'], OTHER)

# A previously nonexistent target cannot be turned into a new file by Peek.
execute 'edit ' .. fnameescape(ROOT .. '/new.py')
setline(1, 'foo')
execute 'buffer ' .. BUF
all = Lookup()
assert_equal(ROOT .. '/new.py', all[-1].path)
Reject([all[-1]])
assert_false(filereadable(ROOT .. '/new.py'))
Intact()

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
