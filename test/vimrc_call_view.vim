vim9script

import '../config/lsp/call_view.vim' as Calls
import '../config/workbench/picker_view.vim' as View

def Ignore(_: number, _: string): bool
  return true
enddef

def Close(_: number, _: any)
enddef

def Render(panel: dict<any>, previous: number = -1): list<string>
  Calls.Draw(panel, previous)
  redraw!
  var pos = popup_getpos(panel.id)
  var rows = getbufline(winbufnr(panel.id), 1, '$')
  assert_equal(1, pos.firstline)
  assert_equal(0, pos.scrollbar)
  assert_equal(len(rows), pos.core_height)
  assert_equal(panel.at, panel.hit.at)
  for text in rows
    assert_true(strwidth(text) <= panel.width, text)
  endfor
  if !empty(panel.rows)
    assert_equal(panel.hit.top + panel.at - panel.hit.first, line('.', panel.id))
    assert_match('^› ', rows[line('.', panel.id) - 1])
  endif
  return rows
enddef

def Test(width: number)
  var id = View.Open('vimrc_test_calls', width, Ignore, Close)
  var target = {label: 'cart.py', lnum: 33, character: 5}
  var path = repeat('library/模块/', 10) .. '价格.py'
  var entries = mapnew(range(32), (_, n) => ({name: '结算' .. n, kind: 'Function', detail: "类型\t详情" .. repeat('甲', 50),
    label: path, lnum: n + 2, character: 3, sites: [target, target]}))
  var prefix = repeat("😀\t甲é", 50)
  var needle = '函数é'
  var source = mapnew(range(1, 65), (_, n) => 'value' .. n)
  source[32] = prefix .. needle .. '()'
  var site = {first: 1, lnum: 33, col: strlen(prefix) + 1, lines: source, length: strlen(needle)}
  var panel: dict<any> = {id: id, width: width, direction: 'outgoing', roots: false,
    trail: [repeat('入口', 50), 'checkout'], query: '', target: target, site: 1, definition: false,
    rows: entries, at: 15, limited: true, skipped: 1, message: '', snapshot: site, scroll: 0, error: ''}
  var rows = Render(panel)
  if width >= 32
    assert_match('被调用者 .*checkout.*16/32+', rows[0])
    assert_match('输入筛选.*调用点 2/2', rows[1])
  endif
  var selected = rows[line('.', id) - 1]
  assert_match('^› 结算15', selected)
  if width >= 70
    assert_match('跳过 1', rows[0])
    assert_match('  函数.*2 处.*价格.py:17:4', selected)
    assert_match('Enter .*→ 深入.*← 返回.*\^J/\^K.*\^F.*Esc', rows[-1])
  endif
  if width >= 100
    assert_match('类型  详情.*…  \+函数', selected)
  endif
  # The list shows the callee. The excerpt belongs to the caller.
  if width >= 24
    assert_match('cart.py:33:6', rows[panel.preview_top - 2])
    var line = match(rows, '^▶')
    assert_true(line >= 0)
    var hits = prop_list(line + 1, {bufnr: winbufnr(id), types: ['JVidePickerIncSearch']})
    assert_equal(1, len(hits))
    assert_equal(needle, strpart(rows[line], hits[0].col - 1, hits[0].length))
    panel.scroll = 100
    rows = Render(panel, panel.hit.first)
    assert_match('value65', rows[-2])
  endif
  var first = panel.hit.first
  var top = popup_getpos(id).line
  var before = rows[line('.', id)]
  panel.at += 1
  panel.snapshot = {}
  panel.error = '正在读取…'
  rows = Render(panel, first)
  assert_equal(0, panel.preview_count)
  assert_equal(first, panel.hit.first)
  assert_equal(top, popup_getpos(id).line)
  assert_equal(trim(before), trim(strpart(rows[line('.', id) - 1], strlen('› '))))
  if width >= 24
    assert_match('正在读取', join(rows))
  endif
  panel.snapshot = site
  panel.error = ''
  panel.direction = 'incoming'
  panel.definition = true
  panel.target = entries[panel.at]
  panel.trail = ['price', 'checkout']
  rows = Render(panel)
  if width >= 70
    assert_match('调用者 · price / checkout', rows[0])
    assert_match('声明', rows[1])
    assert_match('价格.py:18:4', rows[panel.preview_top - 2])
    assert_match('\^F 调用点', rows[-1])
  endif
  panel.roots = true
  panel.trail = []
  panel.rows = [{name: repeat('长名称', 80), kind: 'Method', sites: [], label: '源.py', lnum: 3, character: 0}]
  panel.at = 0
  rows = Render(panel)
  if width >= 70
    assert_match('选择起点', rows[0])
    assert_match('方法', rows[line('.', id) - 1])
    assert_match('Enter 选择起点', rows[-1])
    assert_notmatch('深入\|跳转\|\^F', rows[-1])
  endif
  panel.rows = []
  panel.query = repeat('中文', 50) .. '末'
  panel.message = '没有匹配的符号'
  rows = Render(panel)
  assert_equal(0, panel.hit.count)
  assert_equal(0, panel.preview_count)
  assert_match('末▏', rows[1])
  assert_match('没有匹配', rows[2])
  popup_close(id)
enddef

def Compact()
  var width = View.Width(108)
  var id = View.Open('vimrc_test_calls', width, Ignore, Close)
  assert_equal('picker', getwinvar(id, 'jterm_native_popup_kind'))
  var item = {name: '函数', kind: 'Function', sites: [], label: '源.py', lnum: 3, character: 0}
  var panel: dict<any> = {id: id, width: width, direction: 'incoming', roots: false,
    trail: ['a'], query: '', target: item, site: 0, definition: false, rows: [item], at: 0,
    limited: false, skipped: 0, message: '调用链中已有此符号', snapshot: {}, scroll: 0, error: ''}
  var rows = Render(panel)
  assert_equal(0, panel.preview_count)
  assert_match('调用者', rows[0])
  assert_notmatch('← 返回\|\^F', rows[-1])
  if &lines >= 9
    assert_match('调用链中已有此符号', rows[2])
  endif
  panel.query = repeat('甲', 40) .. '末'
  rows = Render(panel)
  assert_match('末▏', rows[&lines >= 8 ? 1 : 0])
  popup_close(id)
enddef

set lines=36 columns=120
for width in [108, 75, 48, 40, 32, 24, 12]
  Test(width)
endfor
set listchars= fillchars= ambiwidth=double
Test(75)
Test(12)
g:jterm_vim9_popup_keys = true
g:vimrc_native_picker = true
set lines=9 columns=100
Compact()
set lines=7 columns=20
Compact()

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
