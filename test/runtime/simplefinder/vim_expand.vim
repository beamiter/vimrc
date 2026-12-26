vim9script

set nocompatible encoding=utf-8 nomore noswapfile hidden columns=120 lines=28
const RUNTIME = expand('<sfile>:p:h:h')
execute 'set runtimepath^=' .. fnameescape(RUNTIME)
const ROOT = tempname()
mkdir(ROOT)
execute 'cd ' .. fnameescape(ROOT)
for file in ['owner.txt', 'alpha.txt', 'beta.txt']
  writefile(['first', '中文', 'third'], file)
endfor
g:simplefinder_root = ROOT
g:simplefinder_terminal_ui = 1
g:simplefinder_preview = 0
g:simplefinder_debounce_ms = 180
runtime plugin/simplefinder.vim

# Observe the shared popup callback without loading the editor config.
g:expanded = []
g:direct = true
g:warning = ''
def g:VimrcLocalTerminal(): bool
  return g:direct
enddef
def g:VimrcWarn(message: string)
  g:warning = message
enddef
def g:VimrcShowTextPreview(path: string, lnum: number, col: number, Accept: func,
    label: string = '', browse: dict<any> = {}): number
  add(g:expanded, [fnamemodify(path, ':t'), lnum, col])
  g:AcceptExpanded = Accept
  g:browse = browse
  return 1
enddef

def WaitFor(Predicate: func)
  for i in range(300)
    if Predicate()
      return
    endif
    sleep 10m
  endfor
  assert_report('Timeout in ' .. string(getline(1, 5)) .. ' ' .. string(g:expanded))
enddef

edit owner.txt
cursor(2, 4)
SimpleFinderFiles alpha
WaitFor(() => getline(4) =~# 'alpha.txt')
var panel = win_getid()
assert_match('F4 放大', getline('$'))
feedkeys("\<C-u>beta:2:4\<F4>", 'xt')
WaitFor(() => !empty(g:expanded))
assert_equal([['beta.txt', 2, 4]], g:expanded)
assert_equal(panel, win_getid())
assert_false(bufloaded('beta.txt'))

# A late popup action cannot accept a different query or a replaced list.
feedkeys("\<C-u>alpha", 'xt')
WaitFor(() => getline(4) =~# 'alpha.txt')
var stale = popup_create('old preview', {})
setwinvar(stale, 'vimrc_text_preview', true)
g:browse.Pick(stale, 2, 4, {buf: 0, lines: ['first', '中文', 'third']})
assert_match('文件列表已变化', g:warning)
assert_false(empty(popup_getpos(stale)))
assert_notmatch('选中', getline(4))
popup_close(stale)
g:warning = ''
g:AcceptExpanded()
assert_match('文件列表已变化', g:warning)
assert_equal(panel, win_getid())
feedkeys("\<C-u>beta\<F4>\<Esc>", 'xt')
sleep 300m
assert_equal(1, len(g:expanded))
assert_equal(['owner.txt', 2, 4], [bufname(), line('.'), col('.')])

SimpleFinderRecent owner
feedkeys("\<F4>", 'xt')
assert_equal(['owner.txt', 2, 4], g:expanded[-1])
feedkeys("\<Esc>", 'xt')
SimpleFinderLines
assert_equal('', maparg('<F4>', 'n'))
feedkeys("\<Esc>", 'xt')

# Restoring the owner runs BufEnter after the popup validated the file.
badd beta.txt
SimpleFinderBuffers beta
feedkeys("\<F4>", 'xt')
assert_equal('beta.txt', g:expanded[-1][0])
autocmd BufEnter owner.txt ++once call delete('beta.txt')
g:AcceptExpanded()
assert_match('原窗口或文件已变化', g:warning)
assert_equal('owner.txt', bufname())
assert_false(bufloaded('beta.txt'))

g:direct = false
SimpleFinderBuffers
assert_equal('', maparg('<F4>', 'n'))
assert_notmatch('F4', getline('$'))
feedkeys("\<Esc>", 'xt')
g:direct = true
nnoremap <F4> <Nop>
SimpleFinderBuffers
assert_equal('<Nop>', maparg('<F4>', 'n'))
assert_notmatch('F4', getline('$'))
feedkeys("\<Esc>", 'xt')

execute 'cd ' .. fnameescape(RUNTIME)
delete(ROOT, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
