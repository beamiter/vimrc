vim9script

# SimpleCC sends ordinary navigation requests starting at 1. Its daemon
# accepts u64 IDs, so keep our replies out of that sequence and the native
# jump handlers, even when both kinds of request are in flight.
var serial = 0x100000000
var pending: dict<func> = {}

def g:VimrcConfigurePeekRequest()
  # On reload discard old UI callbacks, but keep the reply slots in core.
  map(pending, (_, _) => null_function)
enddef

def g:VimrcCanPeek(): bool
  if !has('popupwin') || !g:VimrcLocalSource() || empty(&filetype) || &binary
      || get(b:, 'vimrc_large_file', 0) || !empty(get(b:, 'vimrc_remote', {}))
      || !empty(get(g:, 'vimrc_remote_workspace', {}))
      || !exists('*simplecc#core#Request') || !exists('*simplecc#core#IsRunning')
      || !exists('*simplecc#PathToUri') || !exists('*simplecc#UriToPath')
      || !exists('*simplecc#WorkbenchSupports')
    return false
  endif
  try
    # WorkbenchSupports reads the running servers for this filetype. The
    # current daemon omits these two capability keys, so either query acts
    # as a readiness probe, not a promise that it can resolve this symbol.
    return call('simplecc#WorkbenchSupports', ['diagnostics'])
      || call('simplecc#WorkbenchSupports', ['document_highlight'])
  catch
    return false
  endtry
enddef

def g:JVideCanCalls(): bool
  try
    return g:VimrcCanPeek() && g:VimrcLocalProjectSource()
      && call('simplecc#WorkbenchSupports', ['call_hierarchy'])
  catch
    return false
  endtry
enddef

def Reply(id: number, event: dict<any>)
  var Callback = remove(pending, id)
  if Callback != null_function
    Callback(event)
  endif
enddef

def Request(kind: string, Callback: func, name: string = '', item: dict<any> = {})
  # IsRunning calls job_status(), which can invoke an exit callback. Only
  # poll the process on explicit invocation, never when enumerating actions.
  if !g:VimrcCanPeek() || !call('simplecc#core#IsRunning', [])
    throw '请在 SimpleCC 语言服务就绪的本地源码中预览'
  endif
  if len(pending) >= 8
    throw '等待中的符号预览请求过多，请稍后再试'
  endif
  serial += 1
  var id = serial
  var req: dict<any> = {id: id, languageId: &filetype}
  if !empty(item)
    req.type = 'callHierarchy/' .. kind
    req.item = item
  else
    req.type = 'textDocument/' .. kind
    req.uri = call('simplecc#PathToUri', [bufname()])
    req.line = line('.') - 1
    req.character = utf16idx(getline('.'), col('.') - 1, true)
  endif
  if kind ==# 'definition'
    req.symbol = expand('<cword>')
  elseif kind ==# 'rename'
    req.newName = name
  endif
  pending[id] = Callback
  # Core routes unmatched replies to SimpleCC, which can jump or APPLY a
  # rename. Only time out the UI. Keep the core slot through cancellation
  # and reload until a reply (or the daemon exit callback) consumes it.
  var sent = 0
  try
    sent = call('simplecc#core#Request', [req, function(Reply, [id]), -1])
  finally
    if sent == 0 && has_key(pending, id)
      remove(pending, id)
      throw '未能发送 SimpleCC 预览请求'
    endif
  endtry
enddef

def g:JVideCallRequest(kind: string, item: dict<any>, Callback: func)
  if !g:JVideCanCalls()
    throw '请在支持调用层次的 SimpleCC 本地源码中查询'
  endif
  if kind ==# 'prepare' && empty(item)
    Request('prepareCallHierarchy', Callback)
  elseif kind ==# 'incoming' || kind ==# 'outgoing'
    Request(kind .. 'Calls', Callback, '', g:JVideCallRaw(item))
  else
    throw '无效的调用层次请求'
  endif
enddef

def g:VimrcPeekRequest(kind: string, Callback: func)
  if index(['definition', 'references', 'implementation', 'typeDefinition'], kind) < 0
    throw '未知的符号预览类型'
  endif
  Request(kind, Callback)
enddef

def g:VimrcRenameRequest(kind: string, name: string, Callback: func)
  if index(['prepareRename', 'rename'], kind) < 0 || !&modifiable || &readonly
      || (kind ==# 'rename' && (empty(trim(name)) || name =~# '[[:cntrl:]]' || strchars(name) > 512))
    throw '需要可编辑的源码与有效的重命名请求'
  endif
  Request(kind, Callback, name)
enddef
