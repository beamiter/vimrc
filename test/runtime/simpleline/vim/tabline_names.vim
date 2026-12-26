vim9script
set nocompatible nomore hidden
const ROOT = expand('<sfile>:p:h:h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
g:simpleline_auto_enable = 0
g:simpleline_git_enabled = 0
g:simpleline_nerdfont = 0
g:simpletabline_superscript_index = 0
g:simpletabline_padding = 1
g:simpletabline_path_mode = 'unique'
g:simpletabline_key_sep = ' '
g:simpletabline_item_sep = ' '
runtime plugin/simpleline.vim
simpleline#Enable()

def Labels(): string
  return simpleline#Tabline()
    ->substitute('%#[^#]*#', '', 'g')
    ->substitute('%\d*\[[^\]]*\]', '', 'g')
    ->substitute('%=', '', 'g')
    ->substitute('%%', '%', 'g')
enddef

set columns=160
edit src/models/config.py
var original = bufnr()
assert_match('1 config.py', Labels())
badd src/metrics/config.py
assert_match('1 models/config.py', Labels())
assert_match('2 metrics/config.py', Labels())
badd tests/models/config.py
assert_match('src/models/config.py', Labels())
assert_match('tests/models/config.py', Labels())
assert_match('2 metrics/config.py', Labels())
bwipeout tests/models/config.py
assert_notmatch('src/models/', Labels())
g:simpletabline_path_mode = 'abbr'
assert_match('s/m/config.py', Labels())
g:simpletabline_path_mode = 'unique'
bwipeout src/metrics/config.py
assert_notmatch('models/', Labels())

execute 'edit ' .. fnameescape('实验100%_very_long_attention_mask_regression_integration.py')
var long_file = bufnr()
setline(1, 'unsaved')
set columns=32
assert_match('1 实验100%.*….*\.py +', Labels())
assert_true(strdisplaywidth(Labels()) <= &columns)
assert_match('100%%', simpleline#Tabline())
simpleline#BufferJump(1)
assert_equal(long_file, bufnr())
set columns=160
simpleline#BufferJump(1)
assert_equal(original, bufnr())
assert_equal("e\u0301…界", jvide#display#Elide("e\u0301xxxx界", 4))
for width in range(1, 12)
  assert_true(strdisplaywidth(jvide#display#Elide('目录/代码/数据处理.py', width)) <= width)
endfor

# A listed :badd file starts unloaded. A hidden unlisted file is still
# loaded. Switching modes exchanges the two without numbering a tool pane.
:%bwipeout!
set columns=160
edit zeta.txt
edit hidden.txt
setlocal nobuflisted
edit tools.txt
setlocal buftype=nofile
edit alpha.txt
badd middle.txt
assert_equal('1 zeta.txt 2 alpha.txt 3 middle.txt', join(split(Labels())))
g:simpletabline_newbuf_side = 'left'
assert_equal('1 middle.txt 2 alpha.txt 3 zeta.txt', join(split(Labels())))
g:simpletabline_listed_only = 0
assert_equal('1 alpha.txt 2 hidden.txt 3 zeta.txt', join(split(Labels())))
simpleline#BufferJump(3)
assert_equal('zeta.txt', bufname())
g:simpletabline_newbuf_side = 'right'
assert_equal('1 zeta.txt 2 hidden.txt 3 alpha.txt', join(split(Labels())))
g:simpletabline_listed_only = 1
simpleline#BufferJump(3)
assert_equal('middle.txt', bufname())

# Long labels used to swallow both distinct parent names, then leave enough
# room for one label only. Reverse lexical order to detect reordered targets.
:%bwipeout!
g:simpletabline_terminal_ui = 1
edit customer-confirmation-xyz-production/src/client/checkout/cart.py
var xyz = bufnr()
setline(1, 'unsaved')
edit customer-confirmation-abc-production/src/client/checkout/cart.py
var abc = bufnr()
for width in [48, 57, 72, 80, 120]
  &columns = width
  var labels = Labels()
  assert_match('1 .*xyz.*cart.py + .*2 .*abc.*cart.py', labels)
  assert_notmatch('#\d\|‹\|›', labels)
  assert_true(strwidth(labels) <= width, labels)
endfor
if has('statusline_click')
  assert_match('%' .. xyz .. '\[simpleline#TablineClick\].*xyz', simpleline#Tabline())
  assert_equal(1, simpleline#TablineClick({button: 'l', minwid: xyz}))
  assert_equal([xyz, true], [bufnr(), &modified])
endif
set columns=180
assert_match('customer-confirmation-xyz-production/src/client/checkout/cart.py +', Labels())
simpleline#BufferJump(2)
assert_equal(abc, bufnr())
set columns=28
assert_match('abc.*cart.py', Labels())
assert_true(strwidth(Labels()) <= &columns)
simpleline#BufferJump(1)
assert_equal(abc, bufnr())

:%bwipeout!
for name in ["e\u0301", "e\u0300"]
  execute 'edit ' .. fnameescape('报表每日例行检查进度-' .. name .. '100%_完整测试版本.py')
endfor
set columns=52
assert_match("1 …e\u0301100%.*\\.py .*2 …e\u0300100%.*\\.py", Labels())
assert_match('100%%', simpleline#Tabline())
set ambiwidth=double
assert_match("1 [~]e\u0301100%.*\\.py .*2 [~]e\u0300100%.*\\.py", Labels())
for width in range(18, 96)
  &columns = width
  assert_true(strwidth(Labels()) <= width, string(width) .. ' ' .. Labels())
endfor
if !empty(v:errors)
  writefile(v:errors, ROOT .. '/tests/tabline-names-errors.log')
  cquit 1
endif
qa!
