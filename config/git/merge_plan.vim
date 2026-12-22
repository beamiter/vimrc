vim9script

# Only complete, column-one marker lines delimit a conflict. An equals
# underline outside a conflict is ordinary source, as are indented examples.
const PREFIX = ['<<<', '|||', '===', '>>>']

def Marker(line: string): string
  if index(PREFIX, strpart(line, 0, 3)) == -1
    return ''
  endif
  var mark = matchstr(line, '^\%(<\{3,}\||\{3,}\|=\{3,}\|>\{3,}\)\ze\%([ \t]\|$\)')
  return mark[0] ==# '=' && !empty(trim(strpart(line, strlen(mark)))) ? '' : mark
enddef

def CheckText(lines: list<string>, checked: list<string> = [])
  g:VimrcValidateDiffText(lines, checked)
  if match(lines, '\r') >= 0
    throw '合并预览不支持混合行尾'
  endif
enddef

def g:VimrcMergeBlocks(lines: list<string>): list<dict<any>>
  CheckText(lines)
  var blocks: list<dict<any>> = []
  var block: dict<any> = {}
  var part = ''
  var width = 0
  var start = 0
  for i in range(len(lines))
    var mark = Marker(lines[i])
    if empty(mark)
      continue
    endif
    var tag = mark[0]
    var size = strlen(mark)
    if empty(part) && tag !=# '<' && (tag ==# '=' || size < 7)
      continue
    endif
    # Short prompt lines, such as Python's >>>, also occur in real code.
    if !empty(part) && mark ==# '>>>' && width >= 7
      continue
    endif
    var label = strtrans(trim(strpart(lines[i], size)))
    if empty(part) && tag ==# '<'
      if len(blocks) >= 1000
        throw '冲突超过 1000 块，请先处理部分内容'
      endif
      width = size
      part = 'ours'
      block = {first: i + 1, width: width, ours_label: label, has_base: false, base: [], base_label: ''}
    elseif empty(part) || width != size || tag ==# '<'
      throw printf('第 %d 行冲突标记缺失、嵌套或宽度不一致', i + 1)
    elseif tag ==# '|' && part ==# 'ours'
      block.ours = lines[start : i - 1]
      block.base_label = label
      block.has_base = true
      part = 'base'
    elseif tag ==# '=' && part !=# 'theirs'
      block[part] = lines[start : i - 1]
      part = 'theirs'
    elseif tag ==# '>' && part ==# 'theirs'
      block.theirs = lines[start : i - 1]
      block.theirs_label = label
      block.last = i + 1
      add(blocks, block)
      part = ''
    else
      throw printf('第 %d 行冲突标记次序错误', i + 1)
    endif
    start = i + 1
  endfor
  if !empty(part)
    throw printf('第 %d 行开始的冲突没有结束', block.first)
  endif
  return blocks
enddef

def g:VimrcMergeChoice(block: dict<any>, choice: any): list<string>
  if type(choice) == v:t_list
    CheckText(choice)
    for line in choice
      var mark = Marker(line)
      if !empty(mark) && !(mark ==# '>>>' && block.width >= 7)
        throw '手工结果中仍有冲突标记'
      endif
    endfor
    return choice
  elseif type(choice) == v:t_string
    if choice ==# 'ours' || choice ==# 'theirs'
      return block[choice]
    elseif choice ==# 'base'
      if !block.has_base
        throw '这个冲突块没有共同基线'
      endif
      return block.base
    elseif choice ==# 'both'
      return block.ours + block.theirs
    elseif choice ==# 'reverse'
      return block.theirs + block.ours
    elseif choice ==# 'delete'
      return []
    endif
  endif
  throw '无效的合并选择'
enddef

# Keep one hunk per contiguous run of resolved markers. Unresolved regions
# are copied byte-for-byte, never synthesized from a displayed label.
def g:VimrcMergeResult(lines: list<string>, blocks: list<dict<any>>, choices: list<any>): dict<any>
  if len(blocks) != len(choices) || blocks !=# g:VimrcMergeBlocks(lines)
    throw '冲突内容或选择已变化，请重新打开'
  endif
  var text: list<string> = []
  var hunks: list<dict<number>> = []
  var starts: list<number> = []
  var pos = 0
  var count = 0
  var custom = 0
  for [i, block] in items(blocks)
    var at = block.first - 1
    if at > pos
      extend(text, lines[pos : at - 1])
    endif
    add(starts, len(text) + 1)
    var choice = choices[i]
    if type(choice) == v:t_string && empty(choice)
      extend(text, lines[at : block.last - 1])
    else
      var part = g:VimrcMergeChoice(block, choice)
      if type(choice) == v:t_list
        custom += strlen(join(part, "\n")) + 1
      endif
      if custom >= 5 * 1024 * 1024 || len(text) + len(part) >= 100000
        throw '合并结果过大'
      endif
      if !empty(hunks) && hunks[-1].old + hunks[-1].removed == at
        hunks[-1].removed += block.last - at
        hunks[-1].added += len(part)
      else
        add(hunks, {old: at, new: len(text), removed: block.last - at, added: len(part)})
      endif
      extend(text, part)
      count += 1
    endif
    pos = block.last
  endfor
  extend(text, lines[pos :])
  if empty(text)
    text = ['']
    if !empty(hunks)
      hunks[-1].added = 1
    endif
  endif
  CheckText(text, lines)
  return {text: text, count: count, hunks: hunks, starts: starts}
enddef
