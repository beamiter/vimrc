vim9script

set nocompatible nomore hidden
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
g:simpletree_daemon_path = g:jvide_daemon_path
g:simpletree_state_file = tempname() .. '/state.json'
g:simpletree_persist_width = 0
g:simpletree_width = 21
g:simpletree_fit_names = 1
g:simpletree_use_nerdfont = 0
g:simpletree_use_system_clipboard = 0
runtime plugin/simpletree.vim

const ROOT = tempname()
const NAME = '部署_100%_transformer_attention_test.py'
const FILE = ROOT .. '/' .. NAME
mkdir(ROOT, 'p')
writefile(['original'], FILE)
execute 'edit ' .. fnameescape(FILE)
var editor = win_getid()
execute 'SimpleTree ' .. fnameescape(ROOT)
var tree = win_getid()
for i in range(200)
  if simpletree#ExternalSelectedPath() ==# FILE
    break
  endif
  sleep 20m
endfor
assert_equal(FILE, simpletree#ExternalSelectedPath())
assert_match('部署.*….*\.py$', getline('.'))
assert_true(strdisplaywidth(getline('.')) <= winwidth(0))
assert_equal('show_path', simpletree#EffectiveKeymap().K)
for key in ['K', 'y', 'f', '<CR>', '<Space>']
  assert_match('<CR>$', maparg(key, 'n'), 'no trailing motion on ' .. key)
endfor

var row = line('.')
simpletree#OnMarkToggle()
cursor(row, 1)
assert_match('….*\.py ✓$', getline('.'))
assert_true(strdisplaywidth(getline('.')) <= winwidth(0))
assert_equal([FILE], simpletree#ExternalMarkedPaths())
simpletree#OnYankPath()
assert_equal(NAME, getreg('"'))

if has('popupwin')
  var before = getcurpos()
  feedkeys('K', 'xt')
  assert_equal(before, getcurpos(), 'showing the path does not move the cursor')
  assert_equal(1, len(popup_list()))
  var popup = popup_list()[0]
  assert_equal(1, getwinvar(popup, 'jterm_native_popup'))
  assert_match('\V' .. NAME, join(getbufline(winbufnr(popup), 1, '$'), ''))
  assert_equal(tree, win_getid())
  assert_equal(NAME, getreg('"'))
  simpletree#OnShowPath()
  assert_equal([], popup_list())
  simpletree#OnShowPath()
  win_gotoid(editor)
  assert_equal([], popup_list(), 'path popup closed on window switch')
  win_gotoid(tree)
endif

# Widen without rescanning or losing the marked target, then shrink again.
vertical resize 58
g:SimpleTreeCaptureWidth()
simpletree#ScheduleLayout()
sleep 140m
assert_match('\V' .. NAME, getline('.'))
vertical resize 20
g:SimpleTreeCaptureWidth()
simpletree#ScheduleLayout()
sleep 140m
assert_match('….*\.py ✓$', getline('.'))
assert_equal(FILE, simpletree#ExternalSelectedPath())
simpletree#OnEnter()
assert_equal(editor, win_getid())
assert_equal(FILE, expand('%:p'))
assert_equal('original', getline(1))

if !empty(v:errors)
  writefile(v:errors, RUNTIME .. '/tests/narrow-errors.log')
  cquit 1
endif
qa!
