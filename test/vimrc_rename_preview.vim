vim9script

set nomore hidden
const BASE = tempname()
const ROOT = BASE .. '/项目 [one]'
const SOURCE = ROOT .. '/a.py'
const OTHER = ROOT .. '/b 中文.py'
const PREFIX = '😀中 '
const ORIGINAL = ['# on disk', PREFIX .. 'name()']
const DISK = ['name() + name()']
const RANGE = {line: 1, character: 4, end_line: 1, end_character: 8}
const EDIT = {operations: [
  {kind: 'edit', uri: 'file://' .. OTHER, edits: [
    {line: 0, character: 9, end_line: 0, end_character: 13, new_text: '新名'},
    {line: 0, character: 0, end_line: 0, end_character: 4, new_text: '新名'}]},
  {kind: 'edit', uri: 'file://' .. SOURCE, edits: [extend(copy(RANGE), {new_text: '新名'})]},
]}
mkdir(BASE .. '/autoload/simplecc', 'p')
mkdir(ROOT .. '/.git', 'p')
writefile(ORIGINAL, SOURCE)
writefile(DISK, OTHER)
execute 'edit ' .. fnameescape(SOURCE)
setlocal filetype=python
setline(1, '# unsaved')
cursor(2, strlen(PREFIX) + 1)
const BUF = bufnr()
const WIN = win_getid()
setqflist([{bufnr: BUF, lnum: 1, text: 'search history'}])
setloclist(0, [{bufnr: BUF, lnum: 2, text: 'compiler'}])
const QF = getqflist({changedtick: 0, id: 0})
const LOC = getloclist(0, {changedtick: 0, id: 0})
setreg('"', 'intact')
@/ = 'preserved'

def Intact()
  assert_equal(WIN, win_getid())
  assert_equal(BUF, bufnr())
  assert_equal(['# unsaved', ORIGINAL[1]], getline(1, '$'))
  assert_true(&modified)
  assert_equal(QF, getqflist({changedtick: 0, id: 0}))
  assert_equal(LOC, getloclist(0, {changedtick: 0, id: 0}))
  assert_equal('preserved', @/)
  assert_equal('intact', getreg('"'))
  assert_equal(ORIGINAL, readfile(SOURCE))
  assert_equal(DISK, readfile(OTHER))
  assert_false(g:VimrcRenameActive())
enddef

def Prompt(): string
  var ids = filter(popup_list(), (_, id) => getwinvar(id, 'vimrc_rename', false))
  assert_equal(1, len(ids))
  return empty(ids) ? '' : join(getbufline(winbufnr(ids[0]), 1, '$'), "\n")
enddef

def Reply(event: dict<any>, n: number = -1)
  var request = remove(g:requests, n)
  var kind = split(request.req.type, '/')[-1]
  call(request.cb, [extend({id: request.req.id, type: kind}, event)])
enddef

def Ready()
  Reply({result: RANGE})
  assert_equal('textDocument/rename', g:requests[-1].req.type)
  assert_equal('新名', g:requests[-1].req.newName)
enddef

def Review()
  Reply({edit: EDIT})
  sleep 15m
  assert_equal('vimrcrename', &filetype)
  assert_equal('nofile', &buftype)
  assert_false(&modifiable)
  assert_false(&buflisted)
  assert_match('name.*→.*新名', getline(1))
  assert_match('2 个文件.*3 处', getline(2))
  assert_match('1 处.*a.py:2:9.*已有未保存', getline(4))
  assert_match('2 处.*b 中文.py:1:1', getline(5))
  assert_match('│  新名() + 新名()', getline(5))
enddef

if empty($VIMRC_TEST_RENAME)
  assert_match('SimpleCC', execute('VimrcRenamePreview'))
  assert_equal('<Cmd>VimrcRenamePreview<CR>', maparg(g:mapleader .. 'lN', 'n'))
  assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_rename_preview'))
endif
var provider =<< trim END
  vim9script
  export def WorkbenchSupports(feature: string): bool
    return true
  enddef
  export def PathToUri(path: string): string
    return 'file://' .. fnamemodify(path, ':p')
  enddef
  export def UriToPath(uri: string): string
    return strpart(uri, 7)
  enddef
END
var core =<< trim END
  vim9script
  export def IsRunning(): bool
    return true
  enddef
  export def Request(req: dict<any>, Cb: func, timeout: number): number
    assert_equal(-1, timeout)
    assert_true(req.id > 0xFFFFFFFF)
    add(g:requests, {req: req, cb: Cb})
    return req.id
  enddef
END
writefile(provider, BASE .. '/autoload/simplecc.vim')
writefile(core, BASE .. '/autoload/simplecc/core.vim')
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(BASE .. '/autoload/simplecc/core.vim')
g:requests = []

# The child of vimrc_rename_keys.vim waits for external keyboard input.
# Respond asynchronously so Vim is waiting inside its mapping-free popup.
def Keyboard(timer: number)
  if !empty(g:requests)
    if g:requests[-1].req.type ==# 'textDocument/prepareRename'
      Reply({result: RANGE})
    else
      assert_equal('新名', g:requests[-1].req.newName)
      Reply({edit: EDIT})
    endif
  endif
  var state = &filetype .. ' ' .. mode(1) .. ' ' .. line('.') .. ' '
    .. (g:VimrcRenameActive() ? 'active ' : 'idle ') .. join(getline(1, 3), '|')
  if state !=# get(g:, 'last_state', '')
    g:last_state = state
    writefile([state], $VIMRC_TEST_RENAME, 'a')
  endif
  if filereadable($VIMRC_TEST_RENAME .. '.done')
    timer_stop(timer)
    Intact()
    delete(BASE, 'rf')
    if !empty(v:errors)
      writefile(v:errors, $VIMRC_TEST_RENAME, 'a')
      cquit 1
    endif
    qall!
  endif
enddef

if !empty($VIMRC_TEST_RENAME)
  autocmd VimEnter * ++once ++nested call timer_start(20, Keyboard, {repeat: -1})
  finish
endif

assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_rename_preview') >= 0)
setlocal readonly
assert_false(g:VimrcCanRenamePreview())
setlocal noreadonly
g:simpleremote_workspace = {kind: 'ssh'}
assert_false(g:VimrcRenamePreview('新名'))
unlet g:simpleremote_workspace
assert_false(g:VimrcRenamePreview("bad\nname"))
assert_equal([], g:requests)

# A fast typist may submit before the server has validated the symbol.
VimrcAction simple_rename_preview
assert_match('正在确认符号', Prompt())
assert_false(g:VimrcReplaceState().available)
assert_false(g:VimrcCanRenamePreview())
var req = g:requests[0].req
assert_equal('textDocument/prepareRename', req.type)
assert_false(has_key(req, 'newName'))
assert_equal([1, 4, 'python', 'file://' .. SOURCE], [req.line, req.character, req.languageId, req.uri])
feedkeys("tmp\<C-U>名x\<BS>\<Left>新\<CR>", 'xt')
assert_equal(1, len(g:requests))
Ready()
Review()
assert_false(bufexists(OTHER))
feedkeys('d', 'xt')
assert_equal('vimrcdiskdiff', &filetype)
assert_equal(['# unsaved', PREFIX .. '新名()'], getline(1, '$'))
assert_false(&modifiable)
feedkeys(']f', 'xt')
assert_equal(['新名() + 新名()'], getline(1, '$'))
feedkeys('[fq', 'xt')
assert_equal('vimrcrename', &filetype)
feedkeys('ja', 'xt')
assert_match('确认整批', getline(3))
assert_equal(3, line('.'))
assert_false(bufexists(OTHER))
assert_equal(ORIGINAL[1], getbufline(BUF, 2)[0])
feedkeys("\<Esc>", 'xt')
assert_equal(5, line('.'))
feedkeys('q', 'xt')
Intact()

VimrcRenamePreview 新名
Ready()
Review()
feedkeys("a\<CR>", 'xt')
assert_equal('rename', g:VimrcLastEditKind())
assert_equal(WIN, win_getid())
assert_equal(['# unsaved', PREFIX .. '新名()'], getline(1, '$'))
const TARGET = bufnr(OTHER)
assert_equal(['新名() + 新名()'], getbufline(TARGET, 1, '$'))
assert_equal(ORIGINAL, readfile(SOURCE))
assert_equal(DISK, readfile(OTHER))
feedkeys(g:mapleader .. 'sc', 'xt')
assert_match('重命名结果.*1/2', getline(1))
assert_match('^\[-\].*重命名前已有修改', getline(4))
assert_match('^\[x\].*重命名 2 处', getline(5))
feedkeys('q', 'xt')
feedkeys(g:mapleader .. 'su', 'xt')
assert_equal(DISK, getbufline(TARGET, 1, '$'))
assert_false(getbufvar(TARGET, '&modified'))
Intact()

# Requery from the original position, or start a fresh name entry.
VimrcRenamePreview 新名
Ready()
Review()
feedkeys('r', 'xt')
assert_equal(WIN, win_getid())
Ready()
Review()
feedkeys('e', 'xt')
Reply({result: {placeholder: 'Other.serverName'}})
assert_match('Other.serverName', Prompt())
feedkeys("tmp\<Esc>", 'xt')
Intact()

# Reject ambiguous responses, unsupported file operations and stale snapshots.
for result in [v:null, {}, {line: 1, end_line: 1, character: 1, end_character: 8}]
  VimrcRenamePreview 新名
  Reply({result: result})
  assert_equal([], g:requests)
  Intact()
endfor
VimrcRenamePreview
Reply({result: {default_behavior: true, placeholder: v:null}})
assert_match('name.*→', Prompt())
feedkeys("\<C-L>\<CR>", 'xt')
assert_match('name.*→.*name', Prompt())
assert_equal([], g:requests)
feedkeys("\<C-U>新名\<CR>", 'xt')
Reply({type: 'error', message: 'not supported'})
Intact()
for event in [{edit: v:null}, {type: 'applyEdit', edit: EDIT},
    {edit: {operations: [EDIT.operations[0], {kind: 'delete', uri: SOURCE}]}}]
  VimrcRenamePreview 新名
  Ready()
  Reply(event)
  Intact()
endfor
VimrcRenamePreview 新名
cursor(1, 1)
Reply({result: RANGE})
assert_equal([], g:requests)
cursor(2, strlen(PREFIX) + 1)
Intact()
VimrcRenamePreview 新名
Ready()
setbufline(TARGET, 1, 'user edit')
Reply({edit: EDIT})
assert_equal(['user edit'], getbufline(TARGET, 1, '$'))
Intact()
setbufline(TARGET, 1, DISK)
setbufvar(TARGET, '&modified', false)

VimrcRenamePreview 新名
Ready()
Review()
setbufline(TARGET, 1, 'changed after review')
feedkeys("a\<CR>", 'xt')
assert_equal('vimrcrename', &filetype)
assert_notmatch('确认整批', getline(3))
assert_equal(['changed after review'], getbufline(TARGET, 1, '$'))
feedkeys('q', 'xt')
Intact()
setbufline(TARGET, 1, DISK)
setbufvar(TARGET, '&modified', false)

# A cancelled or timed-out edit is still claimed by its original core slot.
VimrcRenamePreview 新名
Ready()
feedkeys("\<Esc>", 'xt')
Intact()
VimrcRenamePreview 新名
Reply({edit: EDIT}, 0)
assert_match('正在确认符号', Prompt())
Ready()
VimrcRenameCancel
Reply({edit: EDIT})
Intact()
g:vimrc_rename_timeout = 10
VimrcRenamePreview 新名
Ready()
sleep 40m
Reply({edit: EDIT})
unlet g:vimrc_rename_timeout
Intact()
VimrcRenamePreview 新名
Ready()
Reply({edit: EDIT})
VimrcRenameCancel
sleep 15m
Intact()
VimrcRenamePreview 新名
Ready()
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
Reply({edit: EDIT})
sleep 15m
Intact()
assert_equal([], g:requests)
assert_equal([], popup_list())
assert_equal(1, winnr('$'))

delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
