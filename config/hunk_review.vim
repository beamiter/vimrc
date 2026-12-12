vim9script

# A picker lives only inside the private document preview. The screen (signs,
# line numbers and snapshot buffers) is never an input to text composition.
const GROUP = 'VimrcHunkReview'

# The user's global diffopt still applies to every other window. If it
# suppresses text changes, highlight the start of each exact change here.
def g:VimrcHunkHighlights(snaps: list<dict<any>>, file: dict<any>)
  for snap in snaps
    if get(snap, 'mark', -1) > 0
      silent! matchdelete(snap.mark, snap.win)
      snap.mark = -1
    endif
  endfor
  if &diffopt !~# '\<i\%(case\|white\|blank\)'
    return
  endif
  try
    var blocks = get(file, 'hunks', [])
    if empty(blocks)
      blocks = g:VimrcHunks(file.before, file.after)
    endif
    for [side, snap] in items(snaps)
      var starts: list<number> = []
      for block in blocks
        if (side == 0 ? block.removed : block.added) > 0
          add(starts, (side == 0 ? block.old : block.new) + 1)
        endif
      endfor
      if !empty(starts)
        snap.mark = matchaddpos('DiffChange', starts, 8, -1, {window: snap.win})
      endif
    endfor
  catch
    g:VimrcWarn('当前 diffopt 会隐藏部分差异，请检查空白和大小写')
  endtry
enddef

def Anchor(block: dict<number>, left: bool, length: number): number
  # The empty side of an insertion/deletion has no real line. Use the line
  # following its gap, or the final line when the gap is at EOF.
  return min([length, 1 + (left ? block.old : block.new)])
enddef

def Signs(pick: dict<any>, snaps: list<dict<any>>, visible: bool)
  if !has('signs')
    return
  endif
  if empty(sign_getdefined('VimrcHunkOn'))
    sign_define('VimrcHunkOn', {text: 'x', texthl: 'MoreMsg', numhl: 'MoreMsg'})
    sign_define('VimrcHunkOff', {text: '-', texthl: 'Comment'})
  endif
  for [side, snap] in items(snaps)
    sign_unplace(GROUP, {buffer: snap.buf})
    setwinvar(snap.win, '&signcolumn', visible ? 'yes' : 'no')
    if !visible
      continue
    endif
    var signs: list<dict<any>> = []
    for [i, block] in items(pick.blocks)
      add(signs, {buffer: snap.buf, group: GROUP, id: i + 1,
        name: pick.selected[i] ? 'VimrcHunkOn' : 'VimrcHunkOff',
        lnum: Anchor(block, side == 0, pick.lengths[side]),
        priority: i == pick.focus ? 30 : 20})
    endfor
    sign_placelist(signs)
  endfor
enddef

def Jump(pick: dict<any>, snaps: list<dict<any>>, i: number)
  pick.focus = i
  var block = pick.blocks[i]
  for [side, snap] in items(snaps)
    var pos = Anchor(block, side == 0, pick.lengths[side])
    win_execute(snap.win, printf("call cursor(%d, 1)\nnormal! zv", pos))
  endfor
enddef

def Locate(pick: dict<any>, left: bool, key: string): number
  var row = line('.')
  var here = -1
  var earlier = -1
  var later = len(pick.blocks)
  for [i, block] in items(pick.blocks)
    var start = Anchor(block, left, line('$'))
    var stop = start + max([1, left ? block.removed : block.added])
    if row < start
      later = i
      break
    elseif row >= stop
      earlier = i
    elseif here < 0 || i == pick.focus
      # Two gaps can share an anchor on a one-line file. Preserve the
      # explicit [h / ]h selection and let navigation reach either one.
      here = i
    endif
  endfor
  if key ==# 'x'
    return here
  endif
  return key ==# ']h' ? (here < 0 ? later : here + 1) : (here < 0 ? earlier : here - 1)
enddef

def Overlap(pick: dict<any>, left: bool, span: list<number>): list<number>
  var indices: list<number> = []
  for [i, block] in items(pick.blocks)
    var start = Anchor(block, left, pick.lengths[left ? 0 : 1])
    var end = start + max([1, left ? block.removed : block.added]) - 1
    if start <= span[1] && end >= span[0]
      add(indices, i)
    endif
  endfor
  return indices
enddef

def g:VimrcPickHunk(pick: dict<any>, file: dict<any>, snaps: list<dict<any>>,
    key: string, span: list<number> = [])
  if !has_key(pick, 'blocks')
    var blocks = g:VimrcHunks(file.before, file.after)
    if empty(blocks)
      throw '没有可选择的差异'
    endif
    extend(pick, {blocks: blocks, selected: repeat([false], len(blocks)), focus: -1,
      lengths: [len(file.before), len(file.after)]})
  endif
  if key ==# 'X'
    pick.selected = repeat([index(pick.selected, false) >= 0], len(pick.blocks))
  elseif !empty(span)
    var indices = Overlap(pick, key ==# 'source' || win_getid() == snaps[0].win, span)
    if empty(indices)
      Signs(pick, snaps, true)
      g:VimrcInfo('选区中没有改动块，可用 [h 或 ]h 定位')
      return
    endif
    var select = indexof(indices, (_, i) => !pick.selected[i]) >= 0
    for i in indices
      pick.selected[i] = select
    endfor
    Jump(pick, snaps, indices[0])
  else
    var i = Locate(pick, win_getid() == snaps[0].win, key)
    if i < 0 || i >= len(pick.blocks)
      Signs(pick, snaps, true)
      g:VimrcInfo(key ==# 'x' ? '光标不在改动处，用 [h 或 ]h 定位'
        : i < 0 ? '已经是第一块' : '已经是最后一块')
      return
    endif
    Jump(pick, snaps, i)
    if key ==# 'x'
      pick.selected[i] = !pick.selected[i]
    endif
  endif
  Signs(pick, snaps, true)
  if !empty(span)
    echo printf('已选 %d 块，包含与选区相交的完整改动块', count(pick.selected, true))
  elseif pick.focus >= 0 && key !=# 'X'
    var block = pick.blocks[pick.focus]
    echo printf('第 %d/%d 块  -%d +%d  %s  x 勾选  X 全选/清空', pick.focus + 1,
      len(pick.blocks), block.removed, block.added, pick.selected[pick.focus] ? '已选' : '未选')
  endif
enddef

# Only the disposable right side is temporarily rewritten to show the
# proposed result. A failed rewrite cannot bless a partially modified view.
def Rewrite(snap: dict<any>, lines: list<string>)
  var buf = snap.buf
  setbufvar(buf, '&modifiable', 1)
  try
    setbufvar(buf, '&readonly', 0)
    if setbufline(buf, 1, lines) != 0
        || (getbufinfo(buf)[0].linecount > len(lines) && deletebufline(buf, len(lines) + 1, '$') != 0)
        || getbufline(buf, 1, '$') !=# lines
      throw '无法显示勾选结果，请重新预览'
    endif
  finally
    setbufvar(buf, '&modified', 0)
    setbufvar(buf, '&readonly', 1)
    setbufvar(buf, '&modifiable', 0)
  endtry
  diffupdate
  snap.tick = getbufvar(buf, 'changedtick')
enddef

def g:VimrcPreviewHunks(pick: dict<any>, file: dict<any>, snaps: list<dict<any>>, armed: bool): list<dict<any>>
  if !armed
    if get(pick, 'reduced', false)
      noautocmd Rewrite(snaps[1], file.after)
      pick.reduced = false
    endif
    Signs(pick, snaps, true)
    if pick.focus >= 0
      Jump(pick, snaps, pick.focus)
    endif
    return []
  endif
  var total = count(pick.selected, true)
  if total == 0
    throw '请用 x 勾选改动块，或用 X 全选'
  endif
  var text = g:VimrcHunkText(file.before, file.after, pick.blocks, pick.selected)
  if text ==# file.before
    throw '勾选结果没有产生修改'
  endif
  # Rebase the right offsets after skipping unchecked changes. These exact
  # ranges allow application to leave marks on untouched lines intact.
  var hunks: list<dict<number>> = []
  var delta = 0
  for [i, block] in items(pick.blocks)
    if pick.selected[i]
      add(hunks, extend(copy(block), {new: block.old + delta}))
      delta += block.added - block.removed
    endif
  endfor
  Signs(pick, snaps, false)
  if text !=# file.after
    noautocmd Rewrite(snaps[1], text)
    pick.reduced = true
  endif
  # No earlier selected block precedes this one, so its result starts at
  # the original left offset on both sides, even after skipped insertions.
  var first = pick.blocks[index(pick.selected, true)].old + 1
  for snap in snaps
    win_execute(snap.win, printf("call cursor(%d, 1)\nnormal! zv", first))
  endfor
  return [extend(copy(file), {after: text, count: total, hunks: hunks})]
enddef
