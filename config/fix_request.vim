vim9script

# Use tools that return structured edits without executing a code action.
# Read the current buffer on stdin. Paths are arguments, never shell text.
const MAX_BYTES = 4 * 1024 * 1024
const PROVIDERS = {python: 'ruff', sh: 'shellcheck', bash: 'shellcheck'}
var tools: dict<string> = {}
var active: dict<any> = {}

def g:VimrcFixTool(ft: string = &filetype): string
  var tool = get(PROVIDERS, ft, '')
  return empty(get(tools, tool, '')) || !has('job') || !has('channel') ? '' : tool
enddef

# Both JSON formats use one-based Unicode scalar columns. TextEdit uses
# zero-based UTF-16 offsets, even for tabs, combining marks and emoji.
def Units(lines: list<string>, row: any, col: any): number
  if type(row) != v:t_number || type(col) != v:t_number || row <= 0 || col <= 0
      || row > len(lines) + 1 || col > 20000
    throw '无效的快速修复位置'
  endif
  if row == len(lines) + 1 && col == 1
    return 0
  endif
  if row <= len(lines)
    var byte = byteidxcomp(lines[row - 1], col - 1)
    if byte >= 0
      return utf16idx(lines[row - 1], byte, true)
    endif
  endif
  throw '快速修复位置超出文件范围'
enddef

def Edit(lines: list<string>, item: dict<any>, python: bool): dict<any>
  var first = python ? item.location.row : item.line
  var last = python ? item.end_location.row : item.endLine
  var start = Units(lines, first, python ? item.location.column : item.column)
  var stop = Units(lines, last, python ? item.end_location.column : item.endColumn)
  var text = python ? item.content : item.replacement
  if type(text) != v:t_string || last < first || (first == last && stop < start)
    throw '无效的快速修复内容'
  endif
  return {line: first - 1, character: start, end_line: last - 1, end_character: stop, new_text: text}
enddef

def g:VimrcFixItems(tool: string, path: string, lines: list<string>, data: any): list<dict<any>>
  if index(['ruff', 'shellcheck'], tool) < 0
    throw '未知的快速修复工具'
  endif
  var python = tool ==# 'ruff'
  if !python && type(data) != v:t_dict
    throw '快速修复响应无效'
  endif
  var issues = python ? data : get(data, 'comments', v:null)
  if type(issues) != v:t_list
    throw '快速修复响应无效'
  endif
  var items: list<dict<any>> = []
  var total = 0
  for issue in issues
    if type(issue) != v:t_dict
      throw '快速修复条目无效'
    endif
    var fix = get(issue, 'fix', v:null)
    if type(fix) == v:t_none
      continue
    endif
    var file = get(issue, python ? 'filename' : 'file', v:null)
    if type(file) != v:t_string || type(fix) != v:t_dict
      throw '快速修复条目无效'
    endif
    if file !=# (python ? path : '-') || (python && (get(fix, 'applicability', '') !=# 'safe'
        || type(get(issue, 'cell', v:null)) != v:t_none))
      continue
    endif
    var row = python ? issue.location.row : issue.line
    var col = python ? issue.location.column : issue.column
    Units(lines, row, col)
    var edits = python ? fix.edits : fix.replacements
    var title = python && type(get(fix, 'message', v:null)) == v:t_string ? fix.message : issue.message
    if !python && (type(get(issue, 'code', '')) != v:t_number || issue.code <= 0)
      throw 'ShellCheck 诊断代码无效'
    endif
    var code = python ? issue.code : 'SC' .. issue.code
    if row > len(lines) || type(edits) != v:t_list || empty(edits)
        || type(title) != v:t_string || type(code) != v:t_string || code !~# '^[A-Za-z0-9_-]\{1,40}$'
      throw '快速修复条目无效'
    endif
    total += len(edits)
    if len(items) >= 512 || total > 4096
      throw '快速修复超过 512 条建议或 4096 项编辑'
    endif
    add(items, {lnum: row, col: col, code: code, title: strtrans(strcharpart(title, 0, 256)),
      edits: mapnew(edits, (_, entry) => Edit(lines, entry, python))})
  endfor
  return items
enddef

def g:VimrcStopFixRequest()
  if empty(active)
    return
  endif
  var s = active
  active = {}
  if type(s.job) == v:t_job && job_status(s.job) ==# 'run'
    job_stop(s.job, 'kill')
  endif
  s.job = v:null
enddef

def Finish(s: dict<any>, result: dict<any>)
  if s is active
    g:VimrcStopFixRequest()
    s.Callback(result)
  endif
enddef

def Output(s: dict<any>, text: string)
  if s isnot active
    return
  elseif strlen(s.output) + strlen(text) > MAX_BYTES
    Finish(s, {error: '快速修复输出超过 4 MiB'})
  else
    s.output ..= text
  endif
enddef

def Complete(s: dict<any>, code: any = v:null)
  if s isnot active
    return
  endif
  if type(code) == v:t_number
    s.exit = code
  else
    s.closed = true
  endif
  # The exit callback may run before the last JSON bytes have arrived.
  if !s.closed || type(s.exit) != v:t_number
    return
  endif
  var result: dict<any>
  if index([0, 1], s.exit) < 0
    result = {error: s.tool .. ' 检查失败 ' .. strtrans(trim(s.stderr))}
  elseif !bufloaded(s.buf) || getbufvar(s.buf, 'changedtick') != s.tick
      || getbufinfo(s.buf)[0].name !=# s.path
    result = {error: '缓冲区已变化，请重新检查'}
  else
    try
      var items = g:VimrcFixItems(s.tool, s.path, getbufline(s.buf, 1, '$'), json_decode(s.output))
      result = {items: items}
    catch
      result = {error: s.tool .. ' ' .. (v:exception =~# '^Vim' ? '返回的修复数据无效' : v:exception)}
    endtry
  endif
  Finish(s, result)
enddef

def g:VimrcFixRequest(Callback: func)
  g:VimrcStopFixRequest()
  var path = expand('%:p')
  var tool = g:VimrcFixTool()
  if empty(tool) || !g:VimrcLocalSource() || &readonly || !&modifiable || &binary
      || get(b:, 'vimrc_large_file', 0) || !empty(get(b:, 'vimrc_remote', {}))
      || !empty(get(g:, 'vimrc_remote_workspace', {})) || index(['', 'utf-8'], &fileencoding) < 0
      || path =~# '[[:cntrl:]]' || !filereadable(path) || getftype(path) !=# 'file'
      || resolve(path) !=# path || line('$') >= 100000 || line2byte(line('$') + 1) >= 5 * 1024 * 1024
    Callback({error: '本地 Python 或 Shell 源码需要 Ruff 或 ShellCheck'})
    return
  endif
  var argv = tool ==# 'ruff'
    ? [tools.ruff, 'check', '--no-cache', '--no-fix', '--no-fix-only', '--no-unsafe-fixes',
        '--output-format=json', '--stdin-filename', path, '-']
    : [tools.shellcheck, '--norc', '--format=json1', '-']
  var s: dict<any> = {Callback: Callback, tool: tool, path: path, buf: bufnr(), tick: b:changedtick,
    job: v:null, output: '', stderr: '', exit: v:null, closed: false}
  active = s
  try
    s.job = job_start(argv, {
      cwd: fnamemodify(path, ':h'), env: {SHELLCHECK_OPTS: ''},
      in_io: 'buffer', in_buf: s.buf, out_mode: 'raw', err_mode: 'raw',
      out_cb: (_, text) => Output(s, text),
      err_cb: (_, text) => {
        s.stderr = strcharpart(s.stderr .. text, 0, 240)
      },
      close_cb: (_) => Complete(s),
      exit_cb: (_, code) => Complete(s, code),
    })
  catch
    Finish(s, {error: '无法启动 ' .. tool})
    return
  endtry
  if s is active && job_status(s.job) ==# 'fail'
    Finish(s, {error: '无法启动 ' .. tool})
  endif
enddef

def g:VimrcConfigureFixRequest()
  g:VimrcStopFixRequest()
  # Cache availability on reload. Enumerating workbench actions must not
  # spawn a tool or walk PATH, especially while rendering the status line.
  tools = {ruff: exepath('ruff'), shellcheck: exepath('shellcheck')}
  augroup vimrc_fix_request
    autocmd!
    autocmd VimLeavePre * call g:VimrcStopFixRequest()
  augroup END
enddef

g:VimrcConfigureFixRequest()
