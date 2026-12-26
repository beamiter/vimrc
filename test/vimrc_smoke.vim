vim9script

set nomore

const ROOT = g:vimrc_root
var temp_files: list<string> = []

def EditTemp(name: string, lines: list<string>)
  var dir = tempname()
  mkdir(dir, 'p')
  var path = dir .. '/' .. name
  writefile(lines, path)
  add(temp_files, path)
  add(temp_files, dir)
  execute 'edit ' .. fnameescape(path)
enddef

assert_true(v:version >= 900)
assert_equal(0, get(g:, 'vimrc_plugins_ready', -1))
assert_equal(' ', g:mapleader)
assert_equal(',', g:maplocalleader)

assert_true(&undofile)
assert_true(&swapfile)
assert_true(&writebackup)
assert_false(&backup)
assert_match('/vim/undo//$', &undodir)
assert_match('/vim/swap//$', &directory)
assert_match('/vim/viminfo$', &viminfofile)
assert_equal(2, exists(':VimrcHealth'))
assert_equal(2, exists(':StripWhitespace'))
assert_equal(2, exists(':VimrcUpdate'))
assert_equal(2, exists(':VimrcUpdateCheck'))
assert_equal(2, exists(':VimrcReload'))
assert_equal(2, exists(':VimrcBootstrapStatus'))
assert_equal(2, exists(':VimrcBootstrapRetry'))
assert_equal(2, exists(':VimrcBootstrapStop'))
assert_equal(2, exists(':VimrcRoot'))
assert_equal(2, exists(':VimrcLargeFile'))
assert_equal(2, exists(':QFToggle'))
assert_equal(2, exists(':LLToggle'))
# SimpleRemote only loads with the integrated runtime enabled.
assert_equal(0, exists(':VimrcRemoteConnect'))
assert_equal(0, exists(':VimrcRemoteDisconnect'))
assert_equal(0, exists(':VimrcRemoteOpen'))
assert_equal(0, exists(':VimrcRemoteStatus'))
# VIMRC_SKIP_UPDATE_CHECK=1 必须让启动检查完全不注册，测试不联网。
assert_equal(0, g:vimrc_update_check)
assert_equal(0, exists('#vimrc_update#VimEnter'))
assert_equal(0, exists('#vimrc_simpleplug_bootstrap#VimEnter'))
assert_equal(ROOT .. '/simplecc.json', g:simplecc_config_path)
assert_false(&modeline)
assert_false(&exrc)
assert_equal('single', &ambiwidth)
assert_match('gb18030', &fileencodings)
assert_match('useopen', &switchbuf)
assert_notmatch('newtab', &switchbuf)
assert_match('histogram', &diffopt)
assert_equal(1, exists('g:loaded_matchit'))
assert_true(index(g:vimrc_root_markers, 'compile_commands.json') >= 0)
assert_equal(g:vimrc_root_markers, g:simplefinder_root_markers)
assert_match('block', &virtualedit)
assert_equal('<Cmd>VimrcReload<CR>', maparg('<Space>vr', 'n'))
assert_equal(1, exists('*g:VimrcReload'))
assert_equal(1, exists('*g:VimrcPromptRemoteFind'))
assert_equal(0, exists('*g:VimrcRemotePromptFind'))
assert_match('SimpleRemote 尚未就绪', execute('call g:VimrcPromptRemoteFind()'))
assert_equal(1, exists('*g:VimrcStopUpdateJobs'))

assert_equal(ROOT, g:jvide_root)
assert_equal(-1, index(split(&runtimepath, ','), ROOT .. '/runtime'))
assert_equal(0, exists(':SimpleCCHealth'))
for command in ['JVideBuild', 'JVideBuildStop', 'JVideBuildStatus', 'JVideReload',
    'JVideUpdate', 'JVideUpdateCheck', 'JVideUpdateStop', 'JVideProfile', 'JVideHealth']
  assert_equal(2, exists(':' .. command), command)
endfor

colorscheme habamax
assert_notmatch('cleared', execute('highlight ExtraWhitespace'))

# Native editing motions must remain native.
assert_equal('', maparg('s', 'n'))
assert_equal('', maparg('(', 'n'))
assert_equal('', maparg(')', 'n'))
assert_equal('<Cmd>VimrcSave<CR>', maparg('<Space>fs', 'n'))
assert_equal('<Cmd>VimrcHealth<CR>', maparg('<Space>vh', 'n'))
assert_equal('<Cmd>VimrcUpdateCheck<CR>', maparg('<Space>vc', 'n'))
assert_equal('<Cmd>VimrcUpdate<CR>', maparg('<Space>vu', 'n'))
assert_equal('<Cmd>VimrcRoot<CR>', maparg('<Space>fd', 'n'))
assert_equal('<Cmd>SimpleRemoteDisconnect<CR>', maparg('<Space>rd', 'n'))
assert_equal('<Cmd>call g:VimrcPromptRemoteFind()<CR>', maparg('<Space>rf', 'n'))
assert_equal('<Cmd>SimpleRemoteGit status --short<CR>', maparg('<Space>rg', 'n'))
assert_equal('<Cmd>SimpleRemoteHealth<CR>', maparg('<Space>rh', 'n'))
assert_equal('<Cmd>SimpleRemoteStatus<CR>', maparg('<Space>rs', 'n'))
assert_equal('<Cmd>SimpleRemoteTree<CR>', maparg('<Space>rt', 'n'))
assert_equal('<Cmd>QFToggle<CR>', maparg('<Space>qq', 'n'))
assert_equal('', maparg(',1', 'x'))
assert_equal('', maparg(',1', 'o'))

execute 'edit ' .. fnameescape(ROOT .. '/simplecc.json')
assert_equal('json', &filetype)
assert_equal(2, &shiftwidth)
assert_equal(2, &tabstop)
assert_equal(0, &conceallevel)

execute 'edit ' .. fnameescape(ROOT .. '/README.org')
assert_equal('org', &filetype)
assert_true(&linebreak)
assert_true(&breakindent)

execute 'edit ' .. fnameescape(ROOT .. '/utils/install.sh')
assert_equal('sh', &filetype)
assert_equal(2, &shiftwidth)
assert_equal(0, &conceallevel)
assert_false(&linebreak)

EditTemp('COMMIT_EDITMSG', ['summary', '', 'body'])
setf gitcommit
assert_equal('gitcommit', &filetype)
assert_equal(72, &textwidth)
assert_true(&spell)
setf vim
assert_false(&spell)
assert_equal(0, &textwidth)

EditTemp('Makefile', ['all:', "\t@true"])
assert_equal('make', &filetype)
assert_false(&expandtab)
assert_equal(8, &tabstop)

EditTemp('sample.py', ['def answer():', '    return 42'])
assert_equal('python', &filetype)
assert_true(&expandtab)
assert_equal(4, &shiftwidth)

EditTemp('sample.go', ['package main', '', 'func main() {}'])
assert_equal('go', &filetype)
assert_false(&expandtab)
assert_equal(4, &shiftwidth)
assert_equal(0, &softtabstop)

# Project root discovery is marker-based and :VimrcRoot changes only the
# current window's directory.
var project = tempname()
mkdir(project .. '/.git', 'p')
mkdir(project .. '/src/deep', 'p')
var editorconfig_file = project .. '/.editorconfig'
writefile(['root = true', '', '[*]', 'indent_style = space', 'indent_size = 3'],
  editorconfig_file)
var project_file = project .. '/src/deep/main.rs'
writefile(['fn main() {}'], project_file)
add(temp_files, project_file)
add(temp_files, editorconfig_file)
add(temp_files, project .. '/src/deep')
add(temp_files, project .. '/src')
add(temp_files, project .. '/.git')
add(temp_files, project)
execute 'edit ' .. fnameescape(project_file)
assert_equal(project, g:VimrcProjectRoot())
var saved_markers = g:vimrc_root_markers
g:vimrc_root_markers = []
assert_equal('/', g:VimrcProjectRoot('/'), 'filesystem root must remain a valid cwd')
g:vimrc_root_markers = saved_markers
if exists(':SimpleEditorConfigReload') == 2
  assert_equal(3, &l:shiftwidth)
endif
var old_cwd = getcwd()
g:VimrcCdRoot()
assert_equal(project, getcwd())
execute 'lcd ' .. fnameescape(old_cwd)

# Large-file mode is buffer-local and can be tested with a tiny threshold.
var old_threshold = g:vimrc_large_file_bytes
g:vimrc_large_file_bytes = 32
EditTemp('large.txt', [repeat('x', 80)])
assert_equal(1, get(b:, 'vimrc_large_file', 0))
assert_equal(1, get(b:, 'simpletreesitter_disable', 0))
assert_false(&l:undofile)
assert_false(&l:swapfile)
assert_equal(100, &l:undolevels)
assert_equal('OFF', &l:syntax)
assert_equal('', &l:indentexpr)
assert_false(&l:spell)
assert_match('^BIG ', g:VimrcLargeFileStatusline())
g:VimrcLargeFileStatus()
g:vimrc_large_file_bytes = old_threshold

# Quickfix toggle opens an existing list and closes the same window again.
setqflist([{filename: ROOT .. '/.vimrc', lnum: 1, text: 'smoke'}])
QFToggle
assert_true(getqflist({winid: 0}).winid > 0)
QFToggle
assert_equal(0, getqflist({winid: 0}).winid)
setqflist([])

setloclist(0, [{filename: ROOT .. '/.vimrc', lnum: 1, text: 'smoke'}])
LLToggle
assert_true(getloclist(0, {winid: 0}).winid > 0)
LLToggle
assert_equal(0, getloclist(0, {winid: 0}).winid)
setloclist(0, [])

enew!
setline(1, ['alpha  ', 'beta'])
g:VimrcStripWhitespace()
assert_equal(['alpha', 'beta'], getline(1, '$'))

# statusline 段位只读缓存的状态，落后时才渲染。
g:vimrc_update_status = {}
assert_equal('', g:VimrcUpdateStatusline())
g:vimrc_update_status = {behind: 0, ahead: 2}
assert_equal('', g:VimrcUpdateStatusline())
g:vimrc_update_status = {behind: 'many'}
assert_equal('', g:VimrcUpdateStatusline())
g:vimrc_update_status = 'not-a-dict'
assert_equal('', g:VimrcUpdateStatusline())
g:vimrc_update_status = {behind: 3}
assert_match('3$', g:VimrcUpdateStatusline())
g:vimrc_update_status = {}

# Exercise both source archives and dirty checkouts without touching the
# user's configuration or giving :VimrcUpdate a remote to pull from.
unlet! $GIT_DIR $GIT_WORK_TREE $GIT_INDEX_FILE $GIT_COMMON_DIR $GIT_OBJECT_DIRECTORY
unlet! $GIT_ALTERNATE_OBJECT_DIRECTORIES $GIT_CONFIG_COUNT $GIT_CONFIG_PARAMETERS
$GIT_CONFIG_NOSYSTEM = '1'
$GIT_CONFIG_GLOBAL = '/dev/null'
var update_root = tempname() .. ' config'
mkdir(update_root, 'p')
try
  g:vimrc_context.root = update_root
  assert_match('配置目录不是 git 仓库', execute('VimrcUpdate'))
  system('git init --template= -q ' .. shellescape(update_root))
  assert_equal(0, v:shell_error)
  writefile(['smoke'], update_root .. '/untracked')
  assert_match('有未提交改动', execute('VimrcUpdate'))
finally
  g:vimrc_context.root = ROOT
  delete(update_root, 'rf')
endtry

# Reloading must be idempotent: no duplicate commands, functions or autocmds.
var wildignore_once = &wildignore
var diffopt_once = &diffopt
var clipboard_once = &clipboard
execute 'source ' .. fnameescape(ROOT .. '/.vimrc')
execute 'source ' .. fnameescape(ROOT .. '/.vimrc')
assert_equal(wildignore_once, &wildignore)
assert_equal(diffopt_once, &diffopt)
assert_equal(clipboard_once, &clipboard)
var ft_autocmds = execute('autocmd vimrc_core FileType')
assert_equal(1, count(ft_autocmds, 'VimrcConfigureFiletype'))
# 重复 source 不得堆积 statusline 段位。
assert_equal(1, len(filter(
  copy(g:simpleline_custom_right),
  (_, value) => get(value, 'fn', '') ==# 'g:VimrcUpdateStatusline')))
assert_equal(1, len(filter(
  copy(g:simpleline_custom_right),
  (_, value) => get(value, 'fn', '') ==# 'g:VimrcLargeFileStatusline')))

g:VimrcHealth()
assert_equal(0, get(get(g:, 'vimrc_health_last', {}), 'fail', -1))

for path in reverse(temp_files)
  if isdirectory(path)
    delete(path, 'rf')
  else
    delete(path)
  endif
endfor

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
