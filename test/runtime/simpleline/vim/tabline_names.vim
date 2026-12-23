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
if !empty(v:errors)
  writefile(v:errors, ROOT .. '/tests/tabline-names-errors.log')
  cquit 1
endif
qa!
