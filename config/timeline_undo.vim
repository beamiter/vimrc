vim9script

# The only source-side Ex command that accesses undo data is :wundo. Never
# search 'undodir' or use :undo on the document, even to restore a position.
const MAX_UNDO_BYTES = 16 * 1024 * 1024

def Source(buf: number, tick: number = -1): dict<any>
  if !has('persistent_undo') || !has('popupwin')
    throw '时间线需要 Vim 的持久撤销和弹窗支持'
  endif
  var win = bufwinid(buf)
  if buf <= 0 || win <= 0 || win_id2win(win) <= 0
    throw '原文件窗口已关闭或不在当前标签页'
  endif
  var changed = getbufvar(buf, 'changedtick')
  if tick >= 0 && changed != tick
    throw '原文件已变化，请重新打开时间线'
  endif
  if !empty(getbufvar(buf, '&key'))
    throw '时间线不支持加密文件'
  endif
  if getbufvar(buf, '&buftype') !=# '' || getbufvar(buf, '&undolevels') < 0
      || !empty(getbufvar(buf, 'vimrc_remote', {})) || !empty(get(g:, 'vimrc_remote_workspace', {}))
      || getbufvar(buf, '&binary') || index(['', 'utf-8'], getbufvar(buf, '&fileencoding')) < 0
      || getbufvar(buf, 'vimrc_large_file', 0)
    throw '撤销时间线需要启用撤销且未受大文件保护的本地 UTF-8 普通文件'
  endif
  noautocmd var local = trim(win_execute(win, 'echo g:VimrcLocalSource() ? 1 : 0'))
  if local !=# '1'
    throw '时间线需要本地普通文件'
  endif
  return {win: win, buf: buf, tick: changed, text: g:VimrcDiffWindow(win, buf), tree: undotree(buf)}
enddef

def g:VimrcTimelineUndoRows(buf: number, limit: number): dict<any>
  if limit < 1
    throw '时间线记录上限必须为正数'
  endif
  var source = Source(buf)
  var tree = source.tree
  var rows: list<dict<any>> = []
  # An alternative replaces its sibling. Both changes start at the same
  # previous state. Keep nested branches off Vim's function call stack.
  var pending = [{entries: tree.entries, prev: 0, branch: false}]
  while !empty(pending)
    var path = remove(pending, -1)
    var prev = path.prev
    for item in path.entries
      if has_key(item, 'alt')
        add(pending, {entries: item.alt, prev: prev, branch: true})
      endif
      add(rows, {seq: item.seq, prev: prev, time: item.time, save: get(item, 'save', 0),
        current: item.seq == tree.seq_cur, branch: path.branch})
      prev = item.seq
    endfor
  endwhile
  if !empty(rows)
    sort(rows, (a, b) => b.seq - a.seq)
    # :undo 0 reaches the start of the retained history even after pruning.
    add(rows, {seq: 0, prev: -1, time: 0, save: 0, current: tree.seq_cur == 0, branch: false})
  endif
  return {rows: rows[: limit - 1], limited: len(rows) > limit, total: len(rows),
    current: tree.seq_cur, tick: source.tick}
enddef

def Replay(source: dict<any>, targets: list<number>): dict<list<string>>
  if max(targets) > source.tree.seq_last || empty(source.tree.entries)
    throw '撤销记录不存在，请重新打开时间线'
  endif
  # :wundo syncs an unfinished edit block, which would split the next undo.
  if !source.tree.synced
    throw '请先结束当前编辑，再读取撤销记录'
  endif
  var dir = tempname()
  if empty(dir) || mkdir(dir, '', 0o700) != 1
    throw '无法创建时间线临时目录'
  endif
  var file = dir .. '/history'
  var id = 0
  var versions: dict<list<string>> = {}
  var status = v:statusmsg
  try
    # :wundo inherits the file's permissions. Only its private parent is
    # accessible. The hidden, unnamed popup is automatically wiped on close.
    noautocmd win_execute(source.win, 'silent keepalt keepjumps wundo ' .. fnameescape(file))
    var size = getfsize(file)
    if size <= 0 || size > MAX_UNDO_BYTES
      throw '撤销历史为空或超过 16 MiB，无法读取'
    endif
    noautocmd id = popup_create(source.text, {hidden: true})
    var copybuf = winbufnr(id)
    if id <= 0 || copybuf <= 0 || copybuf == source.buf || getbufvar(copybuf, '&buftype') !=# 'popup'
      throw '无法创建时间线临时缓冲区'
    endif
    noautocmd win_execute(id, ['setlocal noswapfile nomodeline noundofile modifiable undolevels=1000',
      'silent keepalt keepjumps rundo ' .. fnameescape(file)])
    if undotree(copybuf).seq_last != source.tree.seq_last
      throw '无法载入撤销记录'
    endif
    for seq in targets
      noautocmd win_execute(id, 'silent keepalt keepjumps lockmarks undo ' .. seq)
      if undotree(copybuf).seq_cur != seq
        throw '无法定位撤销记录'
      endif
      versions[seq] = g:VimrcDiffWindow(id, copybuf, source.text)
    endfor
  catch /^Vim/
    throw '无法读取撤销记录，请重新打开时间线'
  finally
    delete(file)
    delete(dir, 'd')
    if id > 0
      noautocmd popup_close(id)
    endif
    # Even :silent rundo and :silent undo overwrite the last status message.
    v:statusmsg = status
  endtry
  return versions
enddef

# -1 selects the editor. Resolve both sides against one source and reuse the
# same isolated undo tree for an arbitrary pair, including across branches.
def g:VimrcTimelineUndoPair(buf: number, tick: number, left: number, right: number): list<list<string>>
  if tick < 0 || left < -1 || right < -1
    throw '无效的时间线版本'
  endif
  var source = Source(buf, tick)
  var current = source.tree.seq_cur
  var a = left == -1 ? current : left
  var b = right == -1 ? current : right
  var targets = filter(uniq([a, b]), (_, n) => n != current)
  var versions: dict<list<string>> = empty(targets) ? {} : Replay(source, targets)
  versions[current] = source.text
  return [versions[a], a == b ? copy(versions[b]) : versions[b]]
enddef

def g:VimrcTimelineUndoText(buf: number, tick: number, seq: number): list<string>
  if seq < 0
    throw '无效的时间线版本'
  endif
  return g:VimrcTimelineUndoPair(buf, tick, seq, -1)[0]
enddef
