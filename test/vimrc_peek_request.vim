vim9script

set nomore
const TMP = tempname()
const FILE = TMP .. '/one two.py'
const PREFIX = "e\u0301中😀 "
mkdir(TMP .. '/autoload/simplecc', 'p')
writefile(['# one', PREFIX .. 'target()'], FILE)
execute 'edit ' .. fnameescape(FILE)
setlocal filetype=python
cursor(2, strlen(PREFIX) + 1)

var provider =<< trim END
  vim9script
  export def WorkbenchSupports(feature: string): bool
    return g:ready && &filetype ==# 'python'
  enddef
  export def PathToUri(path: string): string
    return 'file://' .. substitute(fnamemodify(path, ':p'), ' ', '%20', 'g')
  enddef
  export def UriToPath(uri: string): string
    return strpart(uri, 7)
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
g:slots = {}
g:sent = []
g:received = []
g:ready = false
g:polls = 0
g:running = false
g:fail = false

def Got(kind: string, ev: dict<any>)
  add(g:received, [kind, ev])
enddef

def Ask(kind: string)
  g:VimrcPeekRequest(kind, function(Got, [kind]))
enddef

def Reject(kind: string, message: string)
  try
    Ask(kind)
    assert_report('Unexpectedly accepted ' .. kind)
  catch
    assert_match(message, v:exception)
  endtry
enddef

def Deliver(id: number)
  call(remove(g:slots, id), [{id: id, locations: []}])
enddef

# No autoload or network work while enumerating actions.
assert_false(g:VimrcCanPeek())
Reject('definition', 'SimpleCC')
assert_false(exists('*simplecc#core#Request'))
assert_false(exists('*simplecc#WorkbenchSupports'))
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc.vim')
execute 'source ' .. fnameescape(TMP .. '/autoload/simplecc/core.vim')
assert_false(g:VimrcCanPeek())
g:ready = true
assert_true(g:VimrcCanPeek())
assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_peek_definition') >= 0)
assert_equal(0, g:polls)
Reject('definition', 'SimpleCC')
assert_equal(1, g:polls)
g:running = true
setlocal filetype=markdown
assert_false(g:VimrcCanPeek())
setlocal filetype=python
b:vimrc_large_file = 1
Reject('references', 'SimpleCC')
b:vimrc_large_file = 0
g:simpleremote_workspace = {kind: 'ssh'}
Reject('definition', 'SimpleCC')
unlet g:simpleremote_workspace
g:vimrc_remote_workspace = {kind: 'docker'}
Reject('definition', 'SimpleCC')
unlet g:vimrc_remote_workspace
Reject('rename', '预览类型')
assert_equal([], g:sent)

const KINDS = ['definition', 'references', 'implementation', 'typeDefinition']
for kind in KINDS
  Ask(kind)
  var msg = g:sent[-1]
  assert_true(msg.id > 0xFFFFFFFF)
  assert_equal('textDocument/' .. kind, msg.type)
  assert_equal('python', msg.languageId)
  assert_equal('file://' .. TMP .. '/one%20two.py', msg.uri)
  assert_equal([1, 6], [msg.line, msg.character])
  assert_equal(kind ==# 'definition' ? 'target' : '', get(msg, 'symbol', ''))
endfor
assert_equal(4, len(g:slots))
for i in [3, 0, 2, 1]
  Deliver(g:sent[i].id)
  assert_equal([KINDS[i], {id: g:sent[i].id, locations: []}], g:received[-1])
endfor

# A send failure may invoke the callback synchronously and return zero.
# Retired callbacks must not keep slots occupied after the reply.
g:fail = true
for i in range(10)
  Ask('references')
  assert_equal('stopped', g:received[-1][1].message)
endfor
g:fail = false
g:received = []
for i in range(8)
  Ask('definition')
endfor
Reject('definition', '过多')
var ids = keys(g:slots)
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
Reject('definition', '过多')
Deliver(str2nr(remove(ids, 0)))
Ask('references')
for key in ids
  Deliver(str2nr(key))
endfor
assert_equal([], g:received, 'reloaded UI was called for stale requests')
var last = g:sent[-1].id
Deliver(last)
assert_equal([['references', {id: last, locations: []}]], g:received)
assert_equal({}, g:slots)
delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
