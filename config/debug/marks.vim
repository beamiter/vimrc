vim9script

# Breakpoints follow edits via Vim's sign store. Keep the last line numbers
# across :bdelete in this session. No debug state is written to a checkout.
const GROUP = 'JVideBreakpoints'
const STOP = 'JVideStopped'
var catalog: dict<dict<any>> = {}

export def Setup()
  sign_define('JVideBreakpoint', {text: '●', texthl: 'VimrcInspectorError'})
  sign_define('JVideUnverified', {text: '○', texthl: 'WarningMsg'})
  sign_define('JVideStop', {text: '▶', texthl: 'Title', linehl: 'CursorLine'})
enddef

def Signs(buf: number): list<dict<any>>
  return get(get(sign_getplaced(buf, {group: GROUP}), 0, {}), 'signs', [])
enddef

def Place(buf: number, lnum: number, pending: bool = false)
  sign_place(0, GROUP, pending ? 'JVideUnverified' : 'JVideBreakpoint', buf,
    {lnum: lnum, priority: 95})
enddef

def Refresh(entry: dict<any>)
  if entry.buf > 0 && bufloaded(entry.buf)
    entry.lines = uniq(sort(mapnew(Signs(entry.buf), (_, row) => row.lnum), 'n'))
  endif
enddef

export def Attach()
  if empty(catalog) || !g:VimrcLocalProjectSource()
    return
  endif
  var path = expand('%:p')
  var entry = get(catalog, path, {})
  if empty(entry) || entry.buf == bufnr() || entry.root !=# g:VimrcCachedRoot()
    return
  endif
  entry.buf = bufnr()
  for n in entry.lines
    if n <= line('$')
      Place(entry.buf, n)
    endif
  endfor
enddef

export def ForgetBuffer(buf: number)
  for entry in values(catalog)
    if entry.buf == buf
      Refresh(entry)
      entry.buf = 0
      sign_unplace(GROUP, {buffer: buf})
    endif
  endfor
enddef

export def Toggle(root: string, path: string, lnum: number): bool
  Attach()
  var buf = bufnr()
  var rows = Signs(buf)
  var found = filter(copy(rows), (_, row) => row.lnum == lnum)
  if empty(found)
    if len(rows) >= 128 || (!has_key(catalog, path) && len(catalog) >= 128)
      throw 'JVide: 断点过多，请先清除一些断点'
    endif
    Place(buf, lnum)
  else
    for row in found
      sign_unplace(GROUP, {buffer: buf, id: row.id})
    endfor
  endif
  var entry = {root: root, buf: buf, lines: []}
  Refresh(entry)
  catalog[path] = entry
  if empty(entry.lines)
    remove(catalog, path)
  endif
  return empty(found)
enddef

export def All(root: string): dict<list<number>>
  var result: dict<list<number>> = {}
  for [path, entry] in items(catalog)
    if entry.root ==# root
      Refresh(entry)
      if !empty(entry.lines)
        result[path] = copy(entry.lines)
      endif
    endif
  endfor
  return result
enddef

export def Clear(root: string)
  for path in keys(catalog)
    var entry = catalog[path]
    if entry.root ==# root
      if entry.buf > 0
        sign_unplace(GROUP, {buffer: entry.buf})
      endif
      remove(catalog, path)
    endif
  endfor
enddef

export def Confirm(path: string, requested: list<number>, actual: list<any>)
  var entry = get(catalog, path, {})
  if empty(entry) || entry.buf <= 0 || !bufloaded(entry.buf)
    return
  endif
  for row in Signs(entry.buf)
    var pos = index(requested, row.lnum)
    if pos < 0
      continue
    endif
    var reply = get(actual, pos, {})
    var verified = !!get(reply, 'verified', false) && get(reply, 'line', row.lnum) == row.lnum
    var kind = verified ? 'JVideBreakpoint' : 'JVideUnverified'
    if row.name !=# kind
      sign_place(row.id, GROUP, kind, entry.buf, {lnum: row.lnum, priority: 95})
    endif
  endfor
enddef

export def Position(lnum: number = 0)
  sign_unplace(STOP)
  if lnum > 0 && lnum <= line('$')
    sign_place(1, STOP, 'JVideStop', bufnr(), {lnum: lnum, priority: 125})
  endif
enddef
