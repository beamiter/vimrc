vim9script

# A tab owns one frozen left side. Editing, renaming or unloading its source
# later must not silently replace the text that was selected for comparison.
def CanCapture(): bool
  return has('diff') && g:VimrcLocalProjectSource(false)
    && index(['', 'utf-8'], &fileencoding) >= 0
enddef

def g:VimrcCompareState(): dict<bool>
  var selected = !!exists('t:vimrc_compare_left')
  var allowed = CanCapture()
  return {select: allowed, show: allowed && selected, clear: selected}
enddef

def Capture(first: number, last: number, visual: string, through_end: bool): dict<any>
  if !CanCapture()
    throw '请在本地 UTF-8 文本缓冲区中选择对比内容'
  endif
  if first < 1 || last < first || last > line('$') || last - first + 1 >= 100000
      || line2byte(last + 1) - line2byte(first) >= 5 * 1024 * 1024
    throw '所选范围过大，无法对比'
  endif
  var name = empty(bufname()) ? printf('[未命名 %d]', bufnr()) : expand('%:p:~')
  var whole = empty(visual) && first == 1 && last == line('$')
  var text: list<string>
  if empty(visual) || visual ==# 'V'
    text = getline(first, last)
  else
    if !exists('*getregion')
      throw '当前 Vim 不支持 getregion()，请按 V 选择整行'
    endif
    var region = visual
    # Bound virtual space before getregion expands a rectangular selection.
    if visual ==# "\<C-V>"
      var width = abs(virtcol("'<") - virtcol("'>")) + 1
      if through_end
        # The two endpoint lines may both be shorter than an interior line.
        var start = min([virtcol("'<", true)[0], virtcol("'>", true)[0]])
        var longest = max(mapnew(getline(first, last), (_, row) => strdisplaywidth(row)))
        width = max([1, longest - start + 1])
        region ..= string(width)
      endif
      if width >= 20000 || width * (last - first + 1) >= 5 * 1024 * 1024
        throw '块选区过大，无法对比'
      endif
    endif
    text = call('getregion', [getpos("'<"), getpos("'>"),
      {type: region, exclusive: !through_end && &selection ==# 'exclusive'}])
  endif
  if empty(text)
    throw '未选中可对比的文本'
  endif
  g:VimrcValidateDiffText(text)
  var label = whole ? '全文' : printf('%d–%d 行', first, last)
  if whole && !&endofline
    label ..= ' 无末尾换行'
  endif
  return {text: text, name: name, label: label, tabstop: &tabstop}
enddef

def g:VimrcCompare(select: bool, first: number = 1, last: number = line('$'),
    visual: string = '', flip: bool = false, through_end: bool = false): bool
  if !select && !exists('t:vimrc_compare_left')
    g:VimrcWarn('请先在本标签页用 Space fM 选定对比基准')
    return false
  endif
  try
    var snapshot = Capture(first, last, visual, through_end)
    if select
      snapshot.side = '基准'
      t:vimrc_compare_left = snapshot
      g:VimrcInfo(printf('已选定 %s · %s，按 Space fV 对比', strtrans(snapshot.name), snapshot.label))
      return true
    endif
    snapshot.side = '当前'
    var vertical = &columns >= 100 || &lines < 16
    return g:VimrcShowDiff(t:vimrc_compare_left, snapshot, &tabstop, flip ? !vertical : vertical)
  catch
    g:VimrcWarn(v:exception)
    return false
  endtry
enddef

def g:VimrcCompareVisual(select: bool)
  # Capture the special $ column before leaving Visual mode. Use the
  # resulting marks because mode() may report command mode in Ex scripts.
  var to_end = winsaveview().curswant == v:maxcol
  execute "normal! \<Esc>"
  var kind = visualmode()
  g:VimrcCompare(select, line("'<"), line("'>"), kind, false, to_end && kind ==# "\<C-V>")
enddef

def g:VimrcCompareClear()
  unlet! t:vimrc_compare_left
  g:VimrcInfo('已清除本标签页的对比基准')
enddef

command! -range=% VimrcCompareSelect call g:VimrcCompare(true, <line1>, <line2>)
command! -range=% -bang VimrcCompare call g:VimrcCompare(false, <line1>, <line2>, '', <bang>0 ? true : false)
command! VimrcCompareClear call g:VimrcCompareClear()
