vim9script

const MAX_NODES = 512
const MAX_RANGES = 2048
const MAX_BYTES = 1024 * 1024

def Position(p: any): bool
  return type(p) == v:t_dict && type(get(p, 'line', '')) == v:t_number
    && p.line >= 0 && p.line < 100000 && type(get(p, 'character', '')) == v:t_number
    && p.character >= 0 && p.character < 20000
enddef

def Ordered(a: dict<any>, b: dict<any>): bool
  return a.line < b.line || (a.line == b.line && a.character <= b.character)
enddef

def Span(r: any): bool
  return type(r) == v:t_dict && Position(get(r, 'start', 0)) && Position(get(r, 'end', 0))
    && Ordered(r.start, r.end)
enddef

# The location shown to the user and the opaque item sent back for the
# next step must refer to the same symbol. Don't rebuild data from the UI.
def Matches(raw: any, loc: dict<any>): bool
  return type(raw) == v:t_dict && type(get(raw, 'kind', '')) == v:t_number
    && raw.kind >= 1 && raw.kind <= 26
    && type(get(raw, 'name', 0)) == v:t_string && raw.name ==# loc.name
    && type(get(raw, 'uri', 0)) == v:t_string && raw.uri ==# loc.uri
    && Span(get(raw, 'range', 0)) && Span(get(raw, 'selectionRange', 0))
    && Ordered(raw.range.start, raw.selectionRange.start)
    && Ordered(raw.selectionRange.end, raw.range.end)
    && raw.selectionRange.start.line == loc.line && raw.selectionRange.start.character == loc.character
enddef

def Node(loc: dict<any>, root: string, paths: dict<dict<any>>): dict<any>
  var detail = get(loc, 'detail', '')
  if type(get(loc, 'name', 0)) != v:t_string || empty(trim(loc.name))
      || strlen(loc.name) > 2048 || loc.name =~# '[[:cntrl:]]'
      || type(get(loc, 'uri', 0)) != v:t_string || strlen(loc.uri) > 12288
      || type(get(loc, 'kind', 0)) != v:t_string || strlen(loc.kind) > 64 || loc.kind =~# '[[:cntrl:]]'
      || (type(detail) != v:t_string && type(detail) != v:t_none)
      || !Position(loc) || (has_key(loc, 'raw') && !Matches(loc.raw, loc))
    return {}
  endif
  # Share Peek's URI decoding and locality checks, once per file per level.
  if !has_key(paths, loc.uri)
    paths[loc.uri] = get(g:VimrcPeekLocations([loc], root).rows, 0, {})
  endif
  var file = paths[loc.uri]
  if empty(file)
    return {}
  endif
  var node = {path: file.path, label: file.label, lnum: loc.line + 1, character: loc.character,
    name: loc.name, kind: loc.kind, raw: get(loc, 'raw', {}), sites: [],
    detail: type(detail) == v:t_string ? strtrans(strcharpart(detail, 0, 256)) : ''}
  if has_key(loc, 'raw')
    var stop = loc.raw.selectionRange.end
    if stop.line == loc.line && stop.character > loc.character
      node.end_character = stop.character
    endif
  endif
  return node
enddef

def Parent(row: dict<any>, root: string, paths: dict<dict<any>>): dict<any>
  var raw = get(row, 'raw', {})
  if type(raw) == v:t_dict && type(get(row, 'lnum', '')) == v:t_number
      && row.lnum > 0 && type(get(row, 'path', 0)) == v:t_string
      && strlen(json_encode(raw)) <= MAX_BYTES
    var node = Node({uri: get(raw, 'uri', ''), name: get(row, 'name', ''),
      line: row.lnum - 1, character: get(row, 'character', -1),
      kind: get(row, 'kind', ''), raw: raw}, root, paths)
    if !empty(node) && node.path ==# row.path
      return node
    endif
  endif
  throw '无效或不可展开的调用层次节点'
enddef

def g:JVideCallRaw(row: dict<any>): dict<any>
  return Parent(row, '', {}).raw
enddef

def Site(owner: dict<any>, r: any): dict<any>
  if !Position(r)
    return {}
  endif
  var stop = {line: get(r, 'end_line', -1), character: get(r, 'end_character', -1)}
  if !Position(stop) || !Ordered(r, stop)
    return {}
  endif
  var site = {path: owner.path, label: owner.label, lnum: r.line + 1, character: r.character}
  if stop.line == r.line && stop.character > r.character
    site.end_character = stop.character
  endif
  return site
enddef

def g:JVideCallTargets(kind: string, item: dict<any>, event: dict<any>, root: string): dict<any>
  var prepare = kind ==# 'prepare'
  var expected = prepare ? 'callHierarchyPrepare' : kind .. 'Calls'
  var entries = get(event, prepare ? 'items' : 'calls', v:null)
  if !g:VimrcLocalProjectSource(false) || index(['prepare', 'incoming', 'outgoing'], kind) < 0
      || type(get(event, 'type', 0)) != v:t_string || event.type !=# expected
      || type(entries) != v:t_list || (prepare && !empty(item))
    throw '无效的调用层次响应'
  endif
  var paths: dict<dict<any>> = {}
  var parent = prepare ? {} : Parent(item, root, paths)

  # Merge split server results within a single level. A recursive edge
  # back to the parent (or another ancestor) is a valid result.
  var rows: list<dict<any>> = []
  var nodes: dict<number> = {}
  var sites: dict<bool> = {}
  var skipped = 0
  var bytes = MAX_BYTES
  var remaining = MAX_RANGES
  var limited = len(entries) > MAX_RANGES
  for i in range(min([len(entries), MAX_RANGES]))
    var entry = entries[i]
    if type(entry) != v:t_dict
      skipped += 1
      continue
    endif
    var loc = prepare ? entry : get(entry, 'item', {})
    var ranges = prepare ? [] : get(entry, 'from_ranges', [])
    if type(loc) != v:t_dict || type(ranges) != v:t_list
      skipped += 1
      continue
    endif
    bytes -= strlen(json_encode(loc))
    if bytes < 0
      limited = true
      break
    endif
    var row = Node(loc, root, paths)
    if empty(row)
      skipped += 1
      continue
    endif
    var key = json_encode([row.path, row.lnum, row.character, row.name])
    if !has_key(nodes, key)
      if len(rows) == MAX_NODES
        limited = true
        break
      endif
      nodes[key] = len(rows)
      add(rows, row)
    else
      row = rows[nodes[key]]
    endif
    # LSP fromRanges always belong to the caller. For outgoing calls
    # this is the current item, even when the callee lives in another file.
    var owner = kind ==# 'outgoing' ? parent : row
    if len(ranges) > remaining
      limited = true
    endif
    for j in range(min([len(ranges), remaining]))
      remaining -= 1
      var site = Site(owner, ranges[j])
      if empty(site)
        skipped += 1
        continue
      endif
      var id = printf('%d:%d:%d:%d', nodes[key], site.lnum, site.character, get(site, 'end_character', -1))
      if !has_key(sites, id)
        sites[id] = true
        add(row.sites, site)
      endif
    endfor
  endfor
  return {rows: rows, skipped: skipped, limited: limited}
enddef
