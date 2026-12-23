vim9script

import '../config/lsp/peek_view.vim' as Peek
import '../config/workbench/picker_view.vim' as View

def Ignore(_: number, _: string): bool
  return true
enddef

def Close(_: number, _: any)
enddef

def Check(panel: dict<any>): list<string>
  redraw!
  var pos = popup_getpos(panel.id)
  var rows = getbufline(winbufnr(panel.id), 1, '$')
  assert_equal(1, pos.firstline)
  assert_equal(0, pos.scrollbar)
  assert_equal(len(rows), pos.core_height)
  for text in rows
    assert_true(strwidth(text) <= panel.width, text)
  endfor
  return rows
enddef

def Test(width: number)
  var id = View.Open('vimrc_test_peek_view', width, Ignore, Close)
  var label = repeat('library/模块/', 12) .. '源.py'
  var all = mapnew(range(32), (_, n) => ({label: label, lnum: n + 2, character: 3, text: " test\t语句"}))
  var prefix = repeat("😀\t甲é", 50)
  var needle = "函数é"
  var source = mapnew(range(1, 65), (_, n) => 'value' .. n)
  source[32] = prefix .. needle .. repeat('a', 10)
  var site = {first: 1, lnum: 33, col: strlen(prefix) + 1, lines: source, length: strlen(needle)}
  var panel: dict<any> = {id: id, width: width, title: '引用', symbol: 'search', query: '',
    rows: all, all: all, at: 31, limited: false, skipped: 1, message: '',
    snapshot: site, scroll: 0, error: ''}
  Peek.Draw(panel)
  var rows = Check(panel)
  assert_equal(panel.at, panel.hit.at)
  assert_match('^› .*33:4', rows[line('.', id) - 1])
  assert_match('32/32', rows[0])
  if width >= 60
    assert_match('跳过 1', rows[0])
    assert_match('Enter.*\^Q.*\^T', rows[-1])
  endif
  if panel.preview_count > 0
    var target = match(rows, '^▶')
    assert_true(target >= 0)
    var props = prop_list(target + 1, {bufnr: winbufnr(id)})
    var hits = filter(props, (_, prop) => prop.type ==# 'JVidePickerIncSearch')
    assert_equal(1, len(hits))
    assert_equal(needle, strpart(rows[target], hits[0].col - 1, hits[0].length))
    var start = popup_getpos(id).line
    for direction in [-1, 1]
      panel.scroll = direction * 100
      Peek.Draw(panel, panel.hit.first)
      rows = Check(panel)
      assert_true(abs(panel.scroll) < 65)
      assert_match(direction == 1 ? 'value65' : 'value1', join(rows))
      assert_equal(start, popup_getpos(id).line)
    endfor
    panel.snapshot = {}
    panel.error = '正在读取…'
    Peek.Draw(panel)
    rows = Check(panel)
    assert_equal(start, popup_getpos(id).line)
    assert_equal(0, panel.preview_count)
    assert_match('正在读取', join(rows))
  endif
  panel.title = '项目文本'
  panel.semantic_title = ''
  Peek.Draw(panel)
  rows = Check(panel)
  assert_notmatch('\^T\|\^F', rows[-1])
  panel.at = 0
  panel.rows = []
  panel.message = '仅已打开文件'
  panel.query = repeat('中文', 50) .. '末'
  Peek.Draw(panel)
  rows = Check(panel)
  assert_match('末', rows[0])
  assert_match('没有匹配', join(rows))
  assert_equal(0, panel.hit.count)
  popup_close(id)
enddef

def SummaryColumns()
  var id = View.Open('vimrc_test_peek_view', 108, Ignore, Close)
  var short = {label: 'lib/操作.py', lnum: 2, character: 0, text: '调用(甲, 调用)', needle: '调用'}
  var all = [extend(copy(short), {text_col: 1}),
    extend(copy(short), {text_col: strlen('调用(甲, ') + 1}),
    extend(copy(short), {label: repeat('very/deep/', 10) .. 'lib.py'}, 'force')]
  var panel: dict<any> = {id: id, width: 108, title: '项目文本', symbol: '调用', query: '',
    rows: all, all: all, at: 0, limited: false, skipped: 0, message: '',
    snapshot: {}, scroll: 0, error: '正在读取…', semantic_title: '定义'}
  Peek.Draw(panel)
  var rows = Check(panel)
  assert_match('^..….*lib.py:2:1', rows[3])
  var wide = strwidth(strpart(rows[1], 0, stridx(rows[1], short.text)))
  assert_match('\^T 定义', rows[-1])
  panel.rows = all[0 : 1]
  Peek.Draw(panel)
  rows = Check(panel)
  var compact = strwidth(strpart(rows[1], 0, stridx(rows[1], short.text)))
  assert_true(wide > compact && wide <= 69 && compact < 42)
  var buf = winbufnr(id)
  assert_equal([], prop_list(2, {bufnr: buf, types: ['JVidePickerTitle']}))
  var hits = prop_list(3, {bufnr: buf, types: ['JVidePickerTitle']})
  assert_equal(1, len(hits))
  assert_equal(strridx(rows[2], short.needle), hits[0].col - 1)
  assert_equal(strlen(short.needle), hits[0].length)
  popup_close(id)
enddef

def SourceStyles()
  # The excerpt belongs to a different, unsaved buffer. Do not import
  # local or virtual properties, or carry colors across a changedtick.
  var buf = bufadd(tempname())
  bufload(buf)
  var lines = ["\t中文 def hello", 'pass']
  setbufline(buf, 1, lines)
  var name = 'SimpleTreeSitter_TSPeekTest'
  var local = 'SimpleTreeSitter_TSPeekLocal'
  prop_type_add(name, {highlight: 'Function'})
  prop_type_add(local, {highlight: 'Function', bufnr: buf})
  prop_add(1, 9, {type: name, bufnr: buf, length: 3})
  prop_add(1, 0, {type: name, bufnr: buf, text: 'ignore virtual text'})
  prop_add(1, 2, {type: local, bufnr: buf, length: 6})
  var id = View.Open('vimrc_test_peek_view', 64, Ignore, Close)
  var all = [{label: 'lib.py', lnum: 2, character: 0}]
  var site = {first: 1, lnum: 2, col: 1, lines: lines, buf: buf, tick: getbufvar(buf, 'changedtick')}
  var panel: dict<any> = {id: id, width: 64, title: '定义', symbol: 'hello', query: '',
    rows: all, all: all, at: 0, limited: false, skipped: 0, message: '',
    snapshot: site, scroll: 0, error: ''}
  Peek.Draw(panel)
  var rows = Check(panel)
  assert_match('\[+\]', rows[panel.preview_top - 2])
  var props = prop_list(panel.preview_top, {bufnr: winbufnr(id)})
  assert_true(empty(filter(copy(props), (_, p) => p.type ==# local)))
  var syntax = filter(props, (_, p) => p.type ==# name)
  assert_equal(1, len(syntax))
  assert_equal('def', strpart(rows[panel.preview_top - 1], syntax[0].col - 1, syntax[0].length))
  setbufline(buf, 2, 'changed')
  Peek.Draw(panel)
  rows = Check(panel)
  assert_match('目标已变化', rows[panel.preview_top - 2])
  props = prop_list(panel.preview_top, {bufnr: winbufnr(id)})
  assert_true(empty(filter(props, (_, p) => p.type ==# name)))
  popup_close(id)
  execute 'bwipeout! ' .. buf
  prop_type_delete(name)
enddef

def Replacement(width: number)
  var id = View.Open('vimrc_test_peek_view', width, Ignore, Close)
  var buf = winbufnr(id)
  var needle = '函数'
  var prefix = "😀\t值 = "
  var line = prefix .. '函数(函数, 函数)'
  var all: list<dict<any>> = []
  for at in [strlen(prefix), strlen(prefix .. '函数('), strridx(line, needle)]
    add(all, {label: 'src/例子.py', lnum: 17, character: utf16idx(line, at, true),
      needle: needle, text: line, text_col: at + 1})
  endfor
  var source = mapnew(range(1, 34), (_, n) => 'line' .. n)
  source[16] = line
  var site = {first: 1, lnum: 17, col: strridx(line, needle) + 1, lines: source, length: strlen(needle)}
  var panel: dict<any> = {id: id, width: width, title: '项目文本', symbol: needle, query: '例子',
    kind: 'text', rows: all, all: all, at: 2, included: 3, selectable: 3,
    limited: false, skipped: 0, message: '', snapshot: site, scroll: 0, error: ''}
  Peek.Draw(panel)
  var rows = Check(panel)
  assert_equal(3, panel.toggle_width)
  assert_match('3/3', rows[0])
  assert_match('^\[x\] › ', rows[line('.', id) - 1])
  if width >= 100
    assert_match('Enter.*\^E 替换.*\^X 排除.*\^Q 导出.*\^A 本文件多选(3).*\^B 同文件', rows[-1])
  endif
  all[1].excluded = true
  panel.included = 2
  panel.selectable = 2
  Peek.Draw(panel, panel.hit.first)
  rows = Check(panel)
  assert_match('^\[ \] ', rows[panel.hit.top])
  assert_equal(['JVidePickerComment'], mapnew(prop_list(panel.hit.top + 1, {bufnr: buf}), (_, p) => p.type))
  if width >= 32
    assert_match('已选 2.*3/3', rows[0])
  endif
  panel.editing = true
  panel.replacement = '求值&\1'
  Peek.Draw(panel)
  rows = Check(panel)
  assert_match('Enter.*Esc', rows[-1])
  assert_notmatch('\^A\|\^T\|\^Q\|\^V', rows[-1])
  if width >= 100
    assert_match('替换 函数.*求值&.*筛选 例子.*已选 2', rows[0])
    assert_match('^▶.*函数(函数, 函数)', rows[match(rows, '^▶')])
    var after = match(rows, '^+')
    assert_true(after >= panel.preview_top && after < panel.preview_top - 1 + panel.preview_count)
    assert_true(stridx(rows[after], '求值&\1(函数, 求值&\1)') >= 0, rows[after])
    var marks = prop_list(after + 1, {bufnr: buf, types: ['JVidePickerMoreMsg']})
    assert_equal(2, len(marks))
    assert_equal(strridx(rows[after], panel.replacement) + 1, marks[-1].col)
    assert_equal(strlen(panel.replacement), marks[-1].length)
    panel.scroll = 100
    Peek.Draw(panel)
    rows = Check(panel)
    assert_match('line34', join(rows))
    assert_equal(-1, match(rows, '^+'))
    panel.scroll = 0
  endif
  panel.replacement = ''
  Peek.Draw(panel)
  rows = Check(panel)
  assert_match('删除', rows[0])
  if width >= 100
    assert_match('^+.*值 = (函数, )', rows[match(rows, '^+')])
  endif
  panel.replacement = repeat("中文😀é", 64) .. '末'
  Peek.Draw(panel)
  rows = Check(panel)
  assert_match('末▏', rows[0])
  assert_equal(line, source[16])
  all[0].excluded = true
  all[2].excluded = true
  panel.included = 0
  panel.selectable = 0
  Peek.Draw(panel)
  rows = Check(panel)
  assert_match('^\[ \] › ', rows[line('.', id) - 1])
  if panel.preview_count > 0
    assert_match('此项已排除', join(rows))
  endif
  panel.editing = false
  Peek.Draw(panel)
  rows = Check(panel)
  if width >= 100
    assert_match('\^X 勾选', rows[-1])
    assert_notmatch('\^A\|\^L\|\^E\|\^Q', rows[-1])
  endif
  panel.rows = []
  panel.at = 0
  Peek.Draw(panel)
  rows = Check(panel)
  assert_equal(0, panel.toggle_width)
  assert_match('没有匹配', join(rows))
  popup_close(id)
enddef

set lines=36 columns=120
SummaryColumns()
SourceStyles()
for width in [104, 75, 32, 24, 12]
  Test(width)
  Replacement(width)
endfor

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
