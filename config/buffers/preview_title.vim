vim9script

import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

def Hints(tip: string): list<string>
  return [tip .. '  / 查找  * 取词  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
    tip .. '  / 查找  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
    tip .. ' / 查找 Enter 打开 ^V 左右 ^X 上下 F1 Esc',
    tip .. ' Enter 打开 ^V 左右 ^X 上下 F1 Esc', tip .. ' Enter 打开 / 查找 : 定位',
    tip .. ' Enter 打开 / 查找 F1 Esc',
    tip .. ' Enter 打开 F1 Esc', '/ 查找  Enter 打开', 'Enter 打开  Esc', 'Enter  Esc', 'Esc']
enddef

const HINTS = Hints('单击选字')
const SELECTED = Hints('. 原位')
const BROWSE = ['[ 上个  ] 下个  / 查找  * 取词  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
  '[ 上个 ] 下个 / 查找 * 取词 Enter 打开 ^V 左右 ^X 上下 F1',
  '[ 上个 ] 下个 / 查找 * 取词 Enter 打开 F1',
  '[ 上个  ] 下个  / 查找  Enter 打开  F1  Esc', '[ 上个 ] 下个 / 查找 Enter 打开',
  '[ 上个 ] 下个 Enter 打开', '[ 上个 ] 下个', '[ ]  Enter', '[ ]']
const BROWSE_SELECTED = ['[ 上个  ] 下个  / 查找  * 取词  . 原位  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
  '[ 上个 ] 下个 / 查找 * 取词 . 原位 Enter 打开 F1', '[ 上个 ] 下个 / 查找 . 原位 Enter 打开'] + BROWSE
const BROWSE_FOUND = ['[ 上个  ] 下个  N 上一处  n 下一处  / 查找  Enter 打开  F1  Esc',
  '[ 上个 ] 下个 N 上一处 n 下一处 Enter 打开', '[ ]  N 上一处  n 下一处  Enter 打开',
  '[ 上个 ] 下个 Enter 打开', '[ ]  N n  Enter 打开', '[ ]  Enter 打开', 'Enter 打开', 'Enter']
const BROWSE_MISS = ['[ 上个  ] 下个  / 查找  . 原位  F1  Esc', '[ 上个 ] 下个 / 查找 . 原位',
  '[ ]  / 查找  . 原位', '[ ]  . 原位', '. 原位', '.']
const GUIDE = ['单击   选择源码字符', '行号   选择首个非空字符', '双击   打开选中位置',
  'Ctrl-O 后退到上一位置', 'Ctrl-R 前进到下一位置',
  '/      在预览中查找', 'n/N    下一处或上一处',
  '*/#    取词查找下一处或上一处',
  ':      定位到行和字节列', 'zz     回看选中行', 'zt/zb  选中行置顶或置底',
  'Enter  打开', 'Ctrl-T 新标签页', 'Ctrl-V 左右分屏', 'Ctrl-X 上下分屏', 'J/K    选下一行或上一行',
  '← →    逐字选择', '.      恢复原位置', '滚轮   滚动一行', 'PgUp/Dn 翻页', 'Home/End 首尾']
const FIND_GUIDE = ['输入   按字面查找', '大写   区分大小写', '↑ ↓    上一处或下一处', 'Ctrl-U 清空查找',
  'Enter  选中并继续预览', 'Esc    取消查找', 'F1     返回查找']
const FIND_HINTS = ['↑ 上一处  ↓ 下一处  Enter 选中  ^U 清空  F1  Esc 返回',
  '↑ 上一处 ↓ 下一处 Enter 选中 Esc', 'Enter 选中  Esc', 'Enter  Esc', 'Esc']
const FOUND_HINTS = ['N 上一处  n 下一处  / 查找  Enter 打开  ^V 左右  ^X 上下  F1  Esc',
  'N 上一处  n 下一处  / 查找  Enter 打开  F1  Esc', 'N 上一处 n 下一处 Enter 打开', 'Enter 打开', 'Enter']
export const TITLE_KEYS = {Enter: "\<CR>", '^V': "\<C-V>", '^X': "\<C-X>", '^T': "\<C-T>", '^L': "\<C-L>", '^U': "\<C-U>",
  '^O': "\<C-O>", '^R': "\<C-R>", '↑': "\<Up>", '↓': "\<Down>"}

const ADDRESS_GUIDE = ['行号   如 42 或 42:8 字节列', '相对   如 +5 或 -3:4',
  '↑ ↓    上一行或下一行', 'PgUp/Dn 翻页', 'Home/End 首尾', 'Ctrl-U 清空地址',
  'Enter  选中并继续预览', 'Esc    取消定位', 'F1     返回定位']
const ADDRESS_HINTS = ['↑ 上一行  ↓ 下一行  Enter 选中  ^U 清空  F1  Esc 返回',
  '↑ 上一行 ↓ 下一行 Enter 选中 Esc', 'Enter 选中  ^U 清空  Esc', 'Enter 选中  Esc', 'Enter  Esc', 'Esc']

export def Guide(menu: dict<any>): list<string>
  if has_key(menu, 'saved')
    return menu.line ? ADDRESS_GUIDE : FIND_GUIDE
  elseif !empty(menu.hunk_error)
    return ['Esc    返回原位置', 'H      重试选中改动块', 'V      切换手动选行',
      '[ ]    上个或下个文件', '/      在预览中查找', ':      定位到行和字节列']
  endif
  var extra: list<string> = []
  if has_key(menu.browse, 'Pick')
    add(extra, 'Ctrl-L 带回文件列表')
  endif
  if has_key(menu.browse, 'Move')
    add(extra, '[ ]    上个或下个文件')
  endif
  if menu.local_terminal
    if !empty(get(menu.browse, 'hunk', []))
      add(extra, 'H      选中当前 Git 改动块')
    endif
    if menu.anchor > 0
      extend(extra, ['y      复制选中的整行', 'j/k ↑↓ 调整选区终点', 'o      切换选区端点',
        '+      两端各扩一行', '-      两端收窄，至少保留一行', 'V/Esc  取消选区'])
    else
      extend(extra, ['V      从当前行开始选行', '选行后 y 复制选中的整行', '选行后 o 切换选区端点',
        '选行后 +/- 扩选或收窄'])
    endif
    add(extra, menu.anchor > 0 ? 'M      复制选区 Markdown 片段' : 'M      复制本行 Markdown 片段')
    extend(extra, ['Y      复制绝对路径和行列', 'R      复制 jvide 定位命令'])
  endif
  if menu.has_colors || !empty(menu.chip)
    extend(extra, ['c/C    下一个或上一个颜色', 'f/F    切换颜色格式'])
    if menu.anchor == 0
      add(extra, 'y      复制显示的颜色')
    endif
    add(extra, 'e      打开文件并调色')
  endif
  var navigation = menu.anchor > 0 ? [] : ['j/k    向下或向上滚动', 'Esc    返回列表']
  return extra + GUIDE + navigation + ['F1     返回预览']
enddef

def AddressTitle(menu: dict<any>, location: string): string
  menu.controls = [['Enter', ' 选中'], ['↑', ' 上一行'], ['↓', ' 下一行'], ['^U', ' 清空']]
  var valid = !empty(menu.address)
  var invalid = !valid && !empty(menu.query)
  # Keep the field still while typing. Show the resolved address only
  # for relative input or when Vim aligns the requested byte to a glyph.
  var label = '定位'
  if menu.width >= 56
    label ..= ' ' .. Card.Clip(menu.name, min([24, menu.width - 44]), true)
  endif
  var counter = invalid ? '无效' : ''
  if menu.width >= 32
    if valid && menu.query !=# location && menu.query !=# string(menu.lnum)
      counter = '→ ' .. location
    endif
    counter ..= ' 1–' .. len(menu.lines)
  endif
  var hints = valid ? ADDRESS_HINTS : invalid ? ['^U 清空  F1  Esc 返回', '^U 清空  Esc', 'Esc']
    : ['行:字节列  +5  -5  F1  Esc 返回', '行:字节列  F1  Esc', '行:列  Esc', 'Esc']
  return View.MenuTitle(menu, label, menu.width, counter, hints, ':')
enddef

def ColorTitle(menu: dict<any>, location: string): string
  var chip = menu.chip
  var width = menu.width
  var label = chip.copied ? '已复制' : '颜色'
  if width >= 44
    label ..= ' ' .. location
  endif
  var pick = has_key(menu.browse, 'Pick') ? ' ^L 带回' : ''
  var buttons = 'f 格式 y 复制 e 调色'
  var navigation = 'C 上一处 c 下一处 '
  # Prefer an unabridged CSS value to long button labels.
  var room = max([4, width - strwidth(label) - (width >= 32 ? 11 : 3)])
  var value = Card.Clip(Card.Display(chip.value), room)
  var title = label .. ' ' .. value
  var filename = width - strwidth(title .. buttons .. navigation .. pick .. menu.modified) - 6
  if filename >= 8
    title = Card.Clip(menu.name, min([filename, 16]), true) .. menu.modified .. ' ' .. title
  endif
  var hints = [navigation .. buttons .. pick .. ' Enter 打开 F1 Esc',
    navigation .. buttons .. pick, 'C c ' .. buttons .. pick, buttons .. pick, buttons,
    'f y e 调色', 'f y e']
  return View.MenuTitle(menu, title, width, '', hints)
enddef

# Use spare cells after existing actions. A jump should not displace a
# button or change what is under the pointer while the user reads.
def JumpHints(menu: dict<any>, hints: list<string>): list<string>
  if !menu.selected
    return hints
  endif
  var back = menu.jumps.at > 0 ? ' ^O 后退' : ''
  var next = menu.jumps.at + 1 < len(menu.jumps.entries) ? ' ^R 前进' : ''
  if empty(back .. next)
    return hints
  endif
  var options: list<string> = []
  for hint in hints
    add(options, hint .. back .. next)
    if !empty(back) && !empty(next)
      add(options, hint .. next)
    endif
    add(options, hint)
  endfor
  return options
enddef

# The anchor belongs only to this popup. Keep the moving endpoint visible
# in the title even when the user scrolls away from the selected lines.
def RangeTitle(menu: dict<any>, note: string = ''): string
  var width = menu.width
  var first = min([menu.anchor, menu.lnum])
  var last = max([menu.anchor, menu.lnum])
  var count = printf('%d 行', last - first + 1)
  var span = printf('%d–%d', first, last)
  var label = empty(note) ? '选行 ' .. span .. ' · ' .. count : note .. ' ' .. span
  var at = printf('%d:%d', menu.lnum, menu.column)
  if width >= 72
    label = Card.Clip(menu.name, min([16, width - 60]), true) .. menu.modified .. ' ' .. label
  endif
  if strwidth(label .. at) + 15 > width
    at = ''
  endif
  if strwidth(label) + 8 > width
    label = empty(note) ? 'V ' .. count : note
  endif
  if empty(note) && strwidth(label) + 5 > width
    label = 'V' .. (last - first + 1)
  elseif strwidth(label) >= width && note ==# '已复制 ' .. count
    label = '已复制' .. (last - first + 1)
  endif
  var pick = has_key(menu.browse, 'Pick') ? ' ^L 带回' : ''
  var actions = 'y 复制 M 片段 o 另一端' .. pick
  var adjust = actions .. ' + 扩选 - 收窄'
  var hints = [adjust .. ' / 查找 : 定位 Y 位置 R 命令 V 取消 F1 Esc',
    adjust .. ' j/k 调整 / 查找 : 定位 V 取消 F1 Esc', adjust .. ' j/k 调整 V 取消 F1 Esc',
    adjust .. ' V 取消 F1', adjust .. ' F1', adjust, actions .. ' + - F1',
    actions .. ' V 取消 Esc', actions .. ' F1', actions,
    'y 复制 M 片段 V 取消 Esc',
    'y 复制 V 取消', 'y 复制 Esc', 'y Esc', 'y']
  return View.MenuTitle(menu, label, width, at, hints)
enddef

# Replace the title, never a buffer row. Refresh the button hit map with
# it, and let the next normal redraw restore the preview's usual actions.
export def CopyNotice(menu: dict<any>, note: string): string
  if menu.anchor > 0
    return RangeTitle(menu, note)
  endif
  var location = printf('%d:%d', menu.lnum, menu.column)
  var pick = has_key(menu.browse, 'Pick') ? ' ^L 带回' : ''
  var hints = menu.local_terminal
    ? ['Y 位置 R 命令 M 片段 Enter 打开' .. pick .. ' F1 Esc', 'Y 位置 R 命令 M 片段' .. pick,
      'Y 位置 R 命令' .. pick, 'Y 位置 R 命令', 'F1']
    : ['F1 帮助  Esc 返回', 'F1']
  return View.MenuTitle(menu, note, menu.width, location, hints)
enddef

export def Title(menu: dict<any>, last: number): string
  var width = menu.width
  if !empty(menu.hunk_error)
    var note = menu.hunk_error
    if strwidth(note) + 7 > width
      note = get({'纯删除，无可选行': '纯删除', '有未保存的修改': '未保存', '改动块已变化': '块已变',
        '改动块已越界': '已越界', '预览已变化': '已变化', '改动块不可用': '不可用'}, note, note)
    endif
    return View.MenuTitle(menu, note, width, '', ['Esc 返回  F1', 'Esc 返回', 'Esc'])
  endif
  var range = printf('%d–%d/%d', menu.first, last, len(menu.lines))
  var browsing = has_key(menu.browse, 'Move')
  var name = (browsing ? printf('预览 %d/%d', menu.browse.at, menu.browse.count)
    : (width >= 72 ? menu.label : '') .. '预览') .. menu.modified
  var location = printf('%d:%d', menu.lnum, menu.column)
  if menu.line
    return AddressTitle(menu, location)
  endif
  var position = (menu.selected ? '选中 ' : '') .. location
  var find = menu.find
  # Retain file context while moving between previews, but leave the
  # match, its address and the confirmation button usable on narrow screens.
  var term = has_key(menu, 'saved') ? menu.query : get(find, 'query', '')
  var available = width - strwidth(term .. position) - 48
  if browsing && width >= 60
    available = max([12, available])
  endif
  var file = available >= 12 ? Card.Clip(menu.name, min([available, 24]), true) .. ' ' : ''
  if browsing && width >= 36 && width < 60 && !has_key(menu, 'saved')
    # A repeated match can have exactly the same address in every file.
    file = Card.Clip(menu.name, min([12, width - 28]), true) .. ' '
  endif
  if has_key(menu, 'saved')
    menu.controls = [['Enter', ' 选中'], ['↑', ' 上一处'], ['↓', ' 下一处'], ['^U', ' 清空']]
    var counter = find.total > 0 ? printf('%d/%d', find.at, find.total)
      : empty(menu.query) ? '' : '无匹配'
    var hints = find.total > 0 ? FIND_HINTS : ['^U 清空  F1  Esc 返回', '^U 清空  Esc', 'Esc']
    return View.MenuTitle(menu, '查找 ' .. file .. location, width, counter, hints, '/')
  endif
  menu.controls = [['Enter', ' 打开'], ['^V', ' 左右'], ['^X', ' 上下'], ['^T', ' 新页'], ['^L', ' 带回'],
    ['^O', ' 后退'], ['^R', ' 前进'], ['Y', ' 位置'], ['R', ' 命令'], ['M', ' 片段'],
    ['V', menu.anchor > 0 ? ' 取消' : ' 选行'], ['o', ' 另一端'], ['H', ' 选块'], ['+', ' 扩选'], ['-', ' 收窄'],
    ['c', ' 下一处'], ['C', ' 上一处'], ['e', ' 调色'], ['f', ' 格式'], ['y', ' 复制'],
    [':', ' 定位'], ['zz', ' 回看'], ['.', ' 原位'],
    ['[', ' 上个'], [']', ' 下个'], ['/', ' 查找'], ['*', ' 取词'], ['n', ' 下一处'], ['N', ' 上一处']]
  if menu.anchor > 0
    return RangeTitle(menu)
  endif
  var away = menu.lnum < menu.first || menu.lnum > last
  if away && (find.total > 0 || empty(term))
    var side = menu.lnum < menu.first ? '↑ ' : '↓ '
    var label = side .. position
    if width >= 60
      label = Card.Clip(menu.name, 18, true) .. ' ' .. label
    endif
    if strwidth(label .. range) + 12 > width
      range = ''
      label = side .. location
    endif
    return View.MenuTitle(menu, label, width, range, ['zz 回看  : 定位  / 查找  Enter 打开  ^T 新页  F1  Esc',
      'zz 回看  : 定位  Enter 打开', 'zz 回看  Enter', 'zz 回看', 'zz'])
  endif
  if !empty(menu.chip) && (find.total == 0 || menu.chip.copied || menu.chip.value !=# menu.chip.token.text)
    return ColorTitle(menu, location)
  endif
  if find.total > 0
    var label = width >= 54 ? position .. '  /' .. Card.Clip(find.query, min([24, width / 4])) : position
    var heading = file .. label
    var counter = printf('%d/%d', find.at, find.total)
    if browsing && ((width >= 94 && strwidth(heading) <= width - 68) || width < 36)
      var progress = printf('%d/%d ', menu.browse.at, menu.browse.count)
      if strwidth(progress .. heading .. counter) + 2 <= width
        heading = progress .. heading
      endif
    endif
    if strwidth(heading .. counter) + 2 > width
      heading = location
    endif
    var hints = browsing ? BROWSE_FOUND : FOUND_HINTS
    if has_key(menu.browse, 'Pick')
      var neighbors = browsing ? '[ 上个 ] 下个 ' : ''
      var navigation = neighbors .. 'N 上一处 n 下一处 Enter 打开 ^L 带回'
      hints = [navigation .. ' ^T 新页 F1', navigation, neighbors .. 'N n Enter 打开 ^L 带回',
        'N n Enter 打开 ^L 带回', 'Enter 打开 ^L 带回'] + hints
    endif
    return View.MenuTitle(menu, heading, width, counter, JumpHints(menu, hints))
  elseif !empty(term)
    var prefix = width < 52 ? printf('%d/%d', menu.browse.at, menu.browse.count) : name
    var label = prefix .. ' ' .. file .. '/' .. Card.Clip(term, 18)
    if strwidth(label) + 15 > width
      return View.MenuTitle(menu, '无匹配', width, '', BROWSE_MISS)
    endif
    return View.MenuTitle(menu, label, width, '无匹配', BROWSE_MISS)
  endif
  if strwidth(name .. position) + 2 > width
    return View.MenuTitle(menu, strwidth(position) < width ? position : location, width, '', ['Esc'])
  endif
  var room = width - strwidth(name .. position .. range) - 8
  if room < 8
    range = ''
    room = width - strwidth(name .. position) - 4
  endif
  if room > 3
    name ..= ' ' .. Card.Clip(menu.name, room > 26 ? max([16, room - 46]) : room, true)
  endif
  var hints = browsing ? (menu.selected ? BROWSE_SELECTED : BROWSE) : menu.selected ? SELECTED : HINTS
  var neighbors = browsing ? '[ 上个 ] 下个 ' : ''
  var pick = has_key(menu.browse, 'Pick') ? '^L 带回 ' : ''
  var tip = menu.selected ? '. 原位 ' : ''
  var actions = neighbors .. tip .. '/ 查找 : 定位 * 取词 Enter 打开 ' .. pick
  if !empty(pick)
    hints = [neighbors .. ': 定位 Enter 打开 ^L 带回', ': 定位 Enter 打开 ^L 带回', 'Enter 打开 ^L 带回'] + hints
  endif
  if browsing || !empty(pick) || width >= 90
    hints = [actions .. '^T 新页 ^V 左右 ^X 上下 F1 Esc', actions .. '^T 新页 F1',
      neighbors .. '/ 查找 : 定位 Enter 打开 ' .. pick .. '^T 新页',
      neighbors .. '/ 查找 : 定位 Enter 打开 ' .. pick .. 'F1'] + hints
  endif
  if menu.has_colors
    add(menu.controls, ['c', ' 颜色'])
    var action = '/ 查找 : 定位 c 颜色 Enter 打开'
    hints = [neighbors .. action .. ' ' .. pick .. '^T 新页 F1 Esc',
      neighbors .. action .. ' ' .. pick .. 'F1', neighbors .. '/ 查找 c 颜色 Enter 打开',
      '/ 查找 c 颜色 Enter 打开'] + hints
  endif
  if menu.local_terminal && !menu.has_colors
    hints = [actions .. 'V 选行 M 片段 Y 位置 R 命令 ^T 新页 F1',
      actions .. 'V 选行 M 片段 Y 位置 R 命令 F1', actions .. 'Y 位置 R 命令 ^T 新页 F1'] + hints
  endif
  if menu.local_terminal && !empty(get(menu.browse, 'hunk', []))
    var select = 'H 选块 ' .. pick
    hints = [neighbors .. select .. '/ 查找 : 定位 Enter 打开 F1', neighbors .. select .. 'Enter 打开 F1',
      '[ ] ' .. select .. 'F1', select .. 'F1', 'H 选块'] + hints
  endif
  return View.MenuTitle(menu, name .. ' ' .. position, width, range, JumpHints(menu, hints))
enddef
