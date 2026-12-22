vim9script

# Keep range requests separate from both SimpleCC's ordinary formatting IDs
# and the preview IDs in peek_request.vim. The daemon accepts unsigned u64s.
var serial = 0x200000000
var pending: dict<func> = {}

def g:VimrcConfigureFormatRequest()
  # Keep the core slots until their replies arrive, but detach old UI code.
  map(pending, (_, _) => null_function)
enddef

def g:VimrcCanFormatPreview(kind: string): bool
  return index(['format', 'range', 'imports'], kind) >= 0
    && &modifiable && !&readonly && &undolevels >= 0 && index(['', 'utf-8'], &fileencoding) >= 0
    && g:VimrcCanPeek() && (kind ==# 'range' ? !&modified
      || (exists('*simplecc#OnBufOpen') && exists('*simplecc#OnTextChanged')
        && exists('*simplecc#OnBufLeave')) : exists('*simplecc#SaveRequest'))
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), expand('%:p'), b:changedtick, &filetype, &tabstop, &expandtab]
enddef

def Message(value: any): string
  if type(value) != v:t_string || empty(value)
    return 'SimpleCC 请求失败'
  elseif value =~? '-32601\|unhandled method\|method not found\|does not support'
    return '当前语言服务器不支持此操作'
  elseif value =~# '-32801'
    return '语言服务正在同步文件，请稍后重试'
  endif
  return strtrans(strcharpart(value, 0, 200))
enddef

def Result(kind: string, event: any): dict<any>
  if type(event) != v:t_dict
    return {error: 'SimpleCC 响应无效'}
  endif
  if get(event, 'type', '') ==# 'error' || get(event, '_failed', false)
    return {error: Message(get(event, 'message', ''))}
  endif
  # The daemon returns 'formatting' for both whole-document and range edits.
  # Never dispatch a generic code action or accept a workspace edit here.
  var expected = kind ==# 'imports' ? 'organizeImports' : 'formatting'
  var edits = get(event, 'edits', v:null)
  if get(event, 'type', '') !=# expected || type(edits) != v:t_list
      || indexof(['command', 'edit', 'changes', 'operations', 'documentChanges'],
          (_, name) => has_key(event, name)) >= 0
    return {error: 'SimpleCC 未返回当前文件的文本编辑'}
  endif
  if len(edits) > 4096
    return {error: '单次预览不能超过 4096 项编辑'}
  endif
  for edit in edits
    if type(edit) != v:t_dict || type(get(edit, 'new_text', 0)) != v:t_string
        || indexof(['line', 'character', 'end_line', 'end_character'],
            (_, key) => type(get(edit, key, '')) != v:t_number || edit[key] < 0) >= 0
        || has_key(edit, 'uri') || has_key(edit, 'command')
      return {error: 'SimpleCC 返回的文本编辑无效'}
    endif
  endfor
  return {edits: edits}
enddef

def Reply(id: number, kind: string, source: list<any>, event: any)
  if !has_key(pending, id)
    return
  endif
  var Callback = remove(pending, id)
  if Callback == null_function
    return
  endif
  var result: dict<any>
  try
    if Source() !=# source
      result = {error: '源文件或缩进选项已变化，请重新预览'}
    else
      result = Result(kind, event)
    endif
  catch
    result = {error: 'SimpleCC 响应无效'}
  endtry
  Callback(result)
enddef

def RangeRequest(id: number, first: number, last: number, source: list<any>, Cb: func)
  if first < 1 || last < first || last > line('$')
    throw '格式化行范围无效'
  endif
  # Unlike SaveRequest, the range RPC does not flush debounced edits.
  # OnBufLeave is SimpleCC's public flush hook. Call it only for an explicit
  # request over modified text, without triggering unrelated Vim autocmds.
  if &modified
    call('simplecc#OnBufOpen', [])
    call('simplecc#OnTextChanged', [])
    call('simplecc#OnBufLeave', [])
    if Source() !=# source
      throw '同步期间源文件已变化，请重新预览'
    endif
  endif
  var text = getline(last)
  var req = {type: 'textDocument/rangeFormatting', id: id,
    uri: call('simplecc#PathToUri', [bufname()]), languageId: &filetype,
    line: first - 1, character: 0, end_line: last - 1,
    end_character: utf16idx(text, strlen(text), true),
    tab_size: &tabstop, insert_spaces: &expandtab}
  if call('simplecc#core#Request', [req, Cb, -1]) == 0
    throw '未能发送 SimpleCC 选区格式化请求'
  endif
enddef

def g:VimrcFormatRequest(kind: string, first: number, last: number, Callback: func)
  # IsRunning polls the process. Never call it while building a menu.
  var source = Source()
  var ready = false
  try
    ready = g:VimrcCanFormatPreview(kind) && call('simplecc#core#IsRunning', []) && Source() ==# source
  catch
    Callback({error: Message(v:exception)})
    return
  endtry
  if !ready
    Callback({error: '请在 SimpleCC 语言服务已就绪的本地可编辑源码中预览'})
    return
  endif
  if len(pending) >= 8
    Callback({error: '等待中的编辑预览请求过多，请稍后再试'})
    return
  endif
  serial += 1
  var id = serial
  pending[id] = Callback
  var Cb = function(Reply, [id, kind, source])
  try
    # The UI owns the deadline. The core must consume even late replies so
    # they cannot reach SimpleCC's automatic formatting handler.
    if kind ==# 'range'
      RangeRequest(id, first, last, source, Cb)
    else
      var method = kind ==# 'imports' ? 'organizeImports' : 'formatting'
      call('simplecc#SaveRequest', [method, Cb, -1])
    endif
  catch
    # A failed send may already have delivered a synchronous error.
    if has_key(pending, id)
      remove(pending, id)
      Callback({error: Message(v:exception)})
    endif
  endtry
enddef
