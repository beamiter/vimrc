vim9script

set nomore
const TMP = tempname()
const PROJECT = TMP .. '/代码 project'
const FILE1 = PROJECT .. '/src/one.py'
const FILE2 = PROJECT .. '/src/二 [x]:2.py'
mkdir(PROJECT .. '/src', 'p')
mkdir(PROJECT .. '/.git')
mkdir(PROJECT .. '-other')
mkdir(TMP .. '/autoload')
writefile(['# one', 'α = 1', 'tail'], FILE1)
writefile(['start', '😀拼x = 0', 'end'], FILE2)
writefile(['outside'], PROJECT .. '-other/bad.py')
writefile(['large'], PROJECT .. '/big.py')
writefile(['vim9script',
  'export def DiagnosticSnapshot(n: number): dict<any>',
  '  add(g:reads, n)',
  "  if get(g:, 'broken', 0) == n",
  "    throw 'snapshot offline'",
  '  endif',
  "  return deepcopy(get(g:reported, n, {items: []}))",
  'enddef'], TMP .. '/autoload/simplecc.vim')
execute 'set runtimepath^=' .. fnameescape(TMP)

def Popup(name: string): number
  var ids = filter(popup_list(), (_, id) => getwinvar(id, name, false))
  assert_equal(1, len(ids), name)
  return get(ids, 0, 0)
enddef

def Lines(): list<string>
  return getbufline(winbufnr(Popup('vimrc_problems')), 1, '$')
enddef

def Details(): string
  return join(getbufline(winbufnr(Popup('vimrc_problems_preview')), 1, '$'), "\n")
enddef

def Has(id: string): bool
  return index(g:VimrcWorkbenchCapabilities(), id) >= 0
enddef

def Read(path: string): number
  execute 'edit ' .. fnameescape(path)
  return bufnr()
enddef

const OTHER = Read(PROJECT .. '-other/bad.py')
const BIG = Read(PROJECT .. '/big.py')
b:vimrc_large_file = 1
const TWO = Read(FILE2)
const ONE = Read(FILE1)
setline(3, 'unsaved')
cursor(3, 5)
setreg('"', 'intact')
setqflist([{bufnr: ONE, lnum: 2, text: 'search'}])
setloclist(0, [{bufnr: TWO, lnum: 1, text: 'local'}])
redraw
const ORIGIN = win_getid()
const BEFORE = winsaveview()
const HISTORY = getjumplist()
const QF = getqflist({id: 0, changedtick: 0})
const LOC = getloclist(0, {id: 0, changedtick: 0})
assert_false(Has('simple_problems'))
assert_match('SimpleCC', execute('VimrcProblems'))
assert_false(exists('*simplecc#DiagnosticSnapshot'), 'picker must not autoload a provider')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc.vim')
g:reads = []
g:reported = {}
const ERR = {line: 2, column: 8, text: "类型不符\nexpected", kind: 'error'}
const WARN = {line: 3, column: 2, text: 'unused', kind: 'warning'}
const INFO = {line: 2, column: 1, text: 'only info', kind: 'info'}
g:reported[ONE] = {items: [INFO, WARN], total: 2}
g:reported[TWO] = {items: [ERR], total: 1}
g:reported[BIG] = {items: [ERR]}
g:reported[OTHER] = {items: [ERR]}
assert_true(Has('simple_problems'))
assert_true(Has('simple_problems_errors'))
assert_equal(['warning'], getcompletion('VimrcProblems w', 'cmdline'))
assert_match('可选级别', execute('VimrcProblems broken'))
assert_equal([], g:reads, 'actions/completion must not read any diagnostics')
VimrcAction simple_problems
assert_equal([ONE, TWO], g:reads, 'large and sibling projects excluded')
assert_equal(['E  src/二 [x]:2.py:2:8  类型不符 expected', 'W  src/one.py:3:2  unused',
  'I  src/one.py:2:1  only info'], Lines())
assert_match('▶.*😀拼x', Details())
assert_equal('IncSearch', getmatches(Popup('vimrc_problems_preview'))[0].group)
feedkeys("\<Down>", 'xt')
assert_match('▶.*unsaved', Details())
feedkeys("二 EXPECT\<BS>", 'xt')
assert_equal(1, len(Lines()))
assert_match('类型不符', Lines()[0])
assert_equal([ONE, TWO], g:reads, 'filter and preview only use local rows')
feedkeys("X\<CR>", 'xt')
assert_match('无匹配', Lines()[0])
feedkeys("\<C-U>\<C-F>", 'xt')
assert_equal(1, len(Lines()))
assert_match('^E ', Lines()[0])
feedkeys("\<C-F>\<Esc>", 'xt')
assert_equal([], popup_list())
assert_equal(ORIGIN, win_getid())
assert_equal(BEFORE, winsaveview())
assert_equal(HISTORY, getjumplist())
assert_equal('intact', getreg('"'))
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))
assert_true(&modified)

# Refresh bursts use one read per in-scope file and preserve the selected row.
VimrcProblems
feedkeys("\<Down>", 'xt')
g:reads = []
g:reported[ONE].items = [INFO, WARN, {kind: 'error', text: 'new', line: 1, column: 1}]
for i in range(10)
  doautocmd User SimpleCCDiagnosticsChanged
endfor
sleep 150m
assert_equal([ONE, TWO], g:reads)
assert_equal(4, len(Lines()))
assert_equal(3, line('.', Popup('vimrc_problems')))
assert_match('▶.*unsaved', Details())
g:reported[ONE].items = [INFO, WARN]
g:reported[TWO].items = []
feedkeys("\<C-R>\<Esc>", 'xt')
VimrcAction simple_problems_errors
assert_match('无匹配', Lines()[0])
g:reported[TWO].items = [ERR]
doautocmd User SimpleCCDiagnosticsChanged
sleep 120m
assert_match('类型不符', Lines()[0])
# A removed diagnostic cannot accidentally jump during the debounce delay.
g:reported[TWO].items = []
doautocmd User SimpleCCDiagnosticsChanged
feedkeys("\<CR>", 'xt')
assert_equal([], popup_list())
assert_equal(ONE, bufnr())
assert_equal(BEFORE, winsaveview())

# Use the provider's 1-based byte column, even after a surrogate pair and CJK.
g:reported[TWO].items = [ERR]
VimrcProblems error
feedkeys("\<CR>", 'xt')
assert_equal(TWO, bufnr())
assert_equal([2, 8], [line('.'), col('.')])
execute "normal! \<C-O>"
assert_equal(ONE, bufnr())
assert_equal([3, 5], [line('.'), col('.')])
assert_true(&modified)
VimrcProblems info
feedkeys("\<CR>", 'xt')
assert_equal([2, 1], [line('.'), col('.')])
execute "normal! \<C-O>"
assert_equal([3, 5], [line('.'), col('.')])
VimrcProblems error
feedkeys("\<C-V>", 'xt')
assert_equal(2, winnr('$'))
assert_equal(TWO, bufnr())
assert_equal(ONE, winbufnr(ORIGIN))
close

command! SimpleCCAction g:acted = [bufnr(), line('.'), col('.')]
VimrcProblems error
feedkeys("\<C-A>", 'xt')
assert_equal([TWO, 2, 8], get(g:, 'acted', []))
g:acted = []
setlocal readonly
VimrcProblems error
feedkeys("\<C-A>", 'xt')
assert_equal([], g:acted)
setlocal noreadonly
execute 'buffer ' .. ONE
VimrcProblems error
setbufline(TWO, 1, 'changed')
feedkeys("\<CR>", 'xt')
assert_equal(ONE, bufnr(), 'target text changed')
VimrcProblems error
split
feedkeys("\<CR>", 'xt')
assert_equal(ONE, bufnr(), 'origin window changed')
close
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LOC, getloclist(0, {id: 0, changedtick: 0}))

# Even on a long Unicode line the highlighted column stays inside the preview.
var prefix = repeat('文😀', 75)
setbufline(TWO, 2, prefix .. 'problem()')
g:reported[TWO].items = [{kind: 'error', text: 'long', line: 2, column: strlen(prefix) + 1}]
VimrcProblems error
assert_match('▶.*….*problem()', Details())
var preview = Popup('vimrc_problems_preview')
var focus = getmatches(preview)[0].pos1
assert_equal('problem()', strpart(getbufline(winbufnr(preview), focus[0])[0], focus[1] - 1))
feedkeys("\<Esc>", 'xt')
setbufline(TWO, 2, '😀拼x = 0')
g:reported[TWO].items = [ERR]

# Malformed providers, truncation notices, reload and cancellation.
g:reported[ONE] = {total: 300, items: [0, {}, {kind: 'info', line: -1}, WARN]}
g:broken = TWO
VimrcProblems
assert_equal(1, len(Lines()))
assert_match('1+.*快照不可用', popup_getoptions(Popup('vimrc_problems')).title)
var other = popup_create('unrelated', {})
doautocmd User SimpleCCDiagnosticsChanged
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
sleep 120m
assert_equal([other], popup_list())
popup_close(other)
unlet g:broken
VimrcProblems
feedkeys("\<Esc>", 'xt')
assert_equal([], popup_list())

# Virtual files must be attached to the same live connection. Neither a
# matching path left over from an older generation nor a local file qualifies.
g:simpleremote_status = 'ssh:test'
g:simpleremote_workspace = {id: 8, root: '/srv/project', kind: 'ssh', target: 'test'}
def Remote(path: string, generation: number): number
  enew
  execute 'file ' .. fnameescape('remote://' .. path)
  setlocal buftype=acwrite filetype=python
  b:vimrc_remote = {path: path, uri: 'remote://' .. path, generation: generation}
  setline(1, ['code', '😀拼x', 'tail'])
  g:reported[bufnr()] = {items: [ERR]}
  return bufnr()
enddef
Remote('/srv/project/stale.py', 7)
assert_false(Has('simple_problems'))
Remote('/srv/project2/sibling.py', 8)
assert_false(Has('simple_problems'))
const REMOTE = Remote('/srv/project/attached.py', 8)
g:reads = []
VimrcProblems
assert_equal([REMOTE], g:reads)
assert_equal('E  attached.py:2:8  类型不符 expected', Lines()[0])
g:simpleremote_workspace.id = 9
feedkeys("\<CR>", 'xt')
assert_equal([1, 1], [line('.'), col('.')])
assert_equal([], popup_list())
assert_match('已连接', execute('VimrcProblems'))
g:simpleremote_workspace.id = 8
VimrcProblems
doautocmd User SimpleRemoteDisconnected
assert_equal([], popup_list())
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
