vim9script

set nomore
const TMP = tempname()
const FILE = TMP .. '/main module.py'
const URI = 'file://' .. TMP .. '/main%20module.py'
const PREFIX = "😀e\u0301中 "
mkdir(TMP .. '/autoload/simplecc', 'p')
writefile(['def fun():', PREFIX .. 'fun()'], FILE)
execute 'edit ' .. fnameescape(FILE)
setlocal filetype=python
cursor(2, strlen(PREFIX) + 1)

var provider =<< trim END
  vim9script
  export def WorkbenchSupports(feature: string): bool
    return &filetype ==# 'python' && (feature !=# 'call_hierarchy' || g:hierarchy)
  enddef
  export def PathToUri(path: string): string
    return 'file://' .. substitute(fnamemodify(path, ':p'), ' ', '%20', 'g')
  enddef
  export def UriToPath(uri: string): string
    return substitute(strpart(uri, 7), '%20', ' ', 'g')
  enddef
END
var core =<< trim END
  vim9script
  export def IsRunning(): bool
    g:polls += 1
    return g:running
  enddef
  export def Request(req: dict<any>, Cb: func, timeout: number): number
    assert_equal(-1, timeout)
    if g:fail
      Cb({id: req.id, type: 'error', message: 'stopped'})
      return 0
    endif
    add(g:sent, req)
    g:slots[req.id] = Cb
    return req.id
  enddef
END
writefile(provider, TMP .. '/autoload/simplecc.vim')
writefile(core, TMP .. '/autoload/simplecc/core.vim')
execute 'set runtimepath^=' .. fnameescape(TMP)
g:polls = 0
g:hierarchy = false
g:running = false
g:fail = false
g:slots = {}
g:sent = []
g:received = []

def Got(kind: string, ev: dict<any>)
  add(g:received, [kind, ev])
enddef

def Ask(kind: string, node: dict<any> = {})
  g:JVideCallRequest(kind, node, function(Got, [kind]))
enddef

def Reject(kind: string, node: dict<any> = {})
  try
    Ask(kind, node)
    assert_report('unexpected request ' .. kind)
  catch
    assert_notmatch('^Vim', v:exception)
  endtry
enddef

def Deliver(pos: number, event: dict<any>)
  var id = g:sent[pos].id
  call(remove(g:slots, id), [extend(copy(event), {id: id})])
enddef

assert_false(g:JVideCanCalls())
assert_false(exists('*simplecc#core#Request'))
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc/core.vim')
assert_true(g:VimrcCanPeek())
assert_false(g:JVideCanCalls())
Reject('prepare')
g:hierarchy = true
assert_true(g:JVideCanCalls())
assert_equal(0, g:polls)
Reject('prepare')
assert_equal(1, g:polls)
g:running = true
b:vimrc_remote_read = {kind: 'ssh'}
Reject('prepare')
unlet b:vimrc_remote_read
Reject('unknown')
Reject('incoming')
Reject('prepare', {raw: {}})
assert_equal([], g:sent)

Ask('prepare')
var req = g:sent[0]
assert_true(req.id > 0xFFFFFFFF)
assert_equal({id: req.id, type: 'textDocument/prepareCallHierarchy', languageId: 'python',
  uri: URI, line: 1, character: 6}, req)
const SPAN = {start: {line: 0, character: 4}, end: {line: 0, character: 7}}
const RAW = {uri: URI, kind: 12, name: 'fun', range: SPAN, selectionRange: SPAN, data: {depth: 1}}
const EV = {type: 'callHierarchyPrepare', items: [{uri: URI, name: 'fun', kind: 'Function',
  line: 0, character: 4, raw: RAW}]}
Deliver(0, EV)
const NODE = g:JVideCallTargets('prepare', {}, g:received[0][1], TMP).rows[0]
Reject('outgoing', extend(copy(NODE), {name: 'wrong'}))
Ask('incoming', NODE)
g:VimrcPeekRequest('definition', function(Got, ['peek']))
Ask('outgoing', NODE)
assert_equal(3, len(g:slots))
for i in [3, 1]
  var kind = i == 1 ? 'incoming' : 'outgoing'
  var type = kind .. 'Calls'
  assert_equal({id: g:sent[i].id, type: 'callHierarchy/' .. type, languageId: 'python',
    item: RAW}, g:sent[i])
  Deliver(i, {type: type, calls: []})
  assert_equal([kind, {id: g:sent[i].id, type: type, calls: []}], g:received[-1])
endfor
Deliver(2, {locations: []})
assert_equal('peek', g:received[-1][0])
assert_equal({}, g:slots)

# On reload retain the slot so a late reply can't reach SimpleCC's
# ordinary quickfix handler or trigger a second request in a new buffer.
Ask('incoming', NODE)
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
Deliver(4, {type: 'incomingCalls', calls: []})
assert_equal(4, len(g:received))
g:fail = true
for i in range(10)
  Ask('outgoing', NODE)
  assert_equal('stopped', g:received[-1][1].message)
endfor
assert_equal([], getqflist())
assert_equal([2, strlen(PREFIX) + 1], [line('.'), col('.')])
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
