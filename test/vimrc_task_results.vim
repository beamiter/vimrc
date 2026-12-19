vim9script

set nomore hidden
const DIR = tempname()
const ROOT = DIR .. '/proj #中文'
const OTHER = DIR .. '/other'
mkdir(ROOT .. '/.git', 'p')
mkdir(OTHER .. '/.git', 'p')
const MAIN = ROOT .. '/main.py'
const SRC = ROOT .. '/类型 file:one.ts'
const EXTERNAL = OTHER .. '/out.ts'
writefile(['first', 'second'], MAIN)
writefile(['文🙃x', 'other'], SRC)
writefile(['outside'], EXTERNAL)
system('ln -s ' .. shellescape(OTHER) .. ' ' .. shellescape(ROOT .. '/link'))
assert_equal(0, v:shell_error)
execute 'edit ' .. fnameescape(MAIN)
setline(1, '中🙃x')
cursor(2, 3)
const ORIGIN = win_getid()
const POS = getpos('.')
const CWD = getcwd()
const SOURCE = bufnr()

def Run(name: string): number
  execute 'VimrcTask ' .. name
  for attempt in range(500)
    if !g:VimrcTaskState().running
      assert_equal('done', g:VimrcTaskState().phase)
      return g:VimrcTaskState().id
    endif
    sleep 10m
  endfor
  VimrcTaskStop
  assert_report('timeout waiting for task')
  return -1
enddef

def Has(action: string): bool
  return index(g:VimrcWorkbenchCapabilities(), 'simple_task_' .. action) >= 0
enddef

g:vimrc_tasks = {}
g:vimrc_tasks[ROOT] = {
  diagnostics: ['printf', '%s\n', '../other/out.ts:1:1: error: out',
    'link/out.ts:1:1: error: link', 'missing.c:123: error: gone',
    '类型 file:one.ts(1,4): error TS2304: text | let g:injected = 1, related.ts:2:3',
    'main.py:1:4 - warning: current buffer',
    '  --> main.py:2:3', 'main.py:1: note: more info', 'main.py:0: invalid',
    'main.py:1:2147483648: error overflow', 'main.py:4294967298:1: error overflow'],
  quiet: ['printf', 'no output'],
}
assert_false(Has('history'))
assert_false(g:VimrcTaskResults(false))
assert_false(g:VimrcTaskHistory())
assert_false(g:VimrcTaskResults(true, '999'))
setqflist([], ' ', {title: 'original', items: [{bufnr: SOURCE, lnum: 1}]})
setqflist([], ' ', {title: 'newer', items: [{bufnr: SOURCE, lnum: 2}]})
silent colder
setloclist(0, [], ' ', {title: 'local', items: [{bufnr: SOURCE, lnum: 2}]})
const QF = getqflist({id: 0, changedtick: 0})
const LL = getloclist(0, {id: 0, changedtick: 0})
const FIRST = Run('diagnostics')
# Window-changing hooks must never direct scratch writes or local mappings
# to the original, unsaved file.
augroup TaskLogHooks
  autocmd!
  autocmd BufEnter * ++once wincmd p
  autocmd FileType vimrctask ++once wincmd p
augroup END
VimrcTaskLog
autocmd! TaskLogHooks
assert_equal(ORIGIN, win_getid())
assert_true(&modified && &modifiable)
assert_equal('', &buftype)
assert_equal(['中🙃x', 'second'], getline(1, '$'))
assert_equal('', maparg('Q', 'n'))
only
autocmd FileType vimrctask ++once wincmd p
execute 'VimrcTaskLog ' .. FIRST
assert_equal(ORIGIN, win_getid())
assert_true(&modified && &modifiable)
assert_equal(['中🙃x', 'second'], getline(1, '$'))
assert_equal(POS, getpos('.'))
only
assert_equal(QF, getqflist({id: 0, changedtick: 0}))
assert_equal(LL, getloclist(0, {id: 0, changedtick: 0}))
assert_true(Has('history'))
assert_true(Has('quickfix'))
assert_true(Has('locations'))
g:events = 0
autocmd User SimpleResultsChanged g:events += 1
autocmd User SimpleResultsChanged ++once throw 'broken display hook'
assert_true(g:VimrcWorkbenchAction('simple_task_quickfix'))
assert_equal(1, g:events)
assert_equal(3, getqflist({nr: 0}).nr)
assert_equal('newer', getqflist({nr: 2, title: 0}).title)
assert_equal(FIRST, getqflist({context: 0}).context.task_id)
const ROWS = getqflist()
assert_equal(4, len(ROWS))
assert_equal(SRC, fnamemodify(bufname(ROWS[0].bufnr), ':p'))
assert_false(bufloaded(ROWS[0].bufnr))
assert_equal([8, 8, 3, 1], mapnew(ROWS, (_, row) => row.col))
assert_equal(['E', 'W', '', 'I'], mapnew(ROWS, (_, row) => row.type))
assert_equal({task_id: FIRST, log_line: 5}, ROWS[0].user_data)
assert_match('text | let', ROWS[0].text)
assert_false(exists('g:injected'))
assert_equal(LL, getloclist(0, {id: 0, changedtick: 0}))
assert_equal(ORIGIN, win_getid())
assert_equal(POS, getpos('.'))
assert_equal(CWD, getcwd())
assert_true(&modified)
cclose
feedkeys(g:mapleader .. 'tD', 'xt')
assert_equal(ROWS, getloclist(0))
assert_equal(2, g:events)
lclose
const SECOND = Run('quiet')
assert_true(SECOND > FIRST)
assert_false(Has('quickfix'))
assert_false(g:VimrcTaskResults(false))
assert_equal(2, g:events)
assert_equal([string(SECOND), string(FIRST)], getcompletion('VimrcTaskLog ', 'cmdline'))
assert_false(g:VimrcTaskResults(false, string(FIRST) .. 'x'))
execute 'VimrcTaskLocations ' .. FIRST
assert_equal(ROWS, getloclist(0))
lclose

# Pick the older record without Finder. New runs must not repaint the archive.
feedkeys("2\<CR>", 'nt')
assert_true(g:VimrcWorkbenchAction('simple_task_history'))
assert_equal('vimrctask', &filetype)
assert_false(&modifiable)
assert_match('Task #' .. FIRST .. ' diagnostics', getline(1))
const LOG = win_getid()
const ARCHIVE = bufnr()
assert_match('本地文件', execute('VimrcTaskRerun ' .. FIRST))
assert_equal([], getcompletion('VimrcTaskRerun ', 'cmdline'))
win_gotoid(ORIGIN)
Run('quiet')
const QUIET = g:VimrcTaskState().id
assert_equal([string(QUIET), string(SECOND), string(FIRST)],
  getcompletion('VimrcTaskRerun ', 'cmdline'))
assert_equal([string(FIRST)], getcompletion('VimrcTaskRerun ' .. FIRST, 'cmdline'))
for malformed in ['0', '0' .. FIRST, '-' .. FIRST, string(FIRST) .. 'x', '9999']
  assert_match('没有可重跑', execute('VimrcTaskRerun ' .. malformed))
  assert_equal(QUIET, g:VimrcTaskState().id)
endfor
execute 'VimrcTaskRerun ' .. FIRST
for attempt in range(500)
  if !g:VimrcTaskState().running
    break
  endif
  sleep 10m
endfor
assert_equal('done', g:VimrcTaskState().phase)
assert_equal('diagnostics', g:VimrcTaskState().name)
assert_true(g:VimrcTaskState().id > QUIET)
assert_equal(ORIGIN, win_getid())
assert_equal(POS, getpos('.'))
assert_equal(ROWS, getloclist(0))
assert_equal(ROWS, getqflist())
assert_false(exists('g:injected'))
assert_match('Task #' .. FIRST, getbufline(ARCHIVE, 1)[0])
win_gotoid(LOG)
normal Q
assert_equal(FIRST, getqflist({context: 0}).context.task_id)
assert_equal(LOG, win_getid())
cclose
cursor(5, 1)
execute "normal \<CR>"
assert_equal(SRC, expand('%:p'))
assert_equal([1, 8], [line('.'), col('.')])
close
assert_equal(ORIGIN, win_getid())
# A navigation hook that moves focus must not move the other window's
# cursor to a coordinate parsed for the requested file.
const BEFORE_JUMP = getpos('.')
execute 'VimrcTaskLog ' .. FIRST
cursor(5, 1)
autocmd BufEnter * ++once wincmd p
execute "normal \<CR>"
assert_equal(ORIGIN, win_getid())
assert_equal(BEFORE_JUMP, getpos('.'))
only
execute 'edit ' .. fnameescape(EXTERNAL)
assert_false(Has('history'))
assert_equal([], getcompletion('VimrcTaskLog ', 'cmdline'))
assert_false(g:VimrcTaskResults(false, string(FIRST)))
execute 'VimrcTaskLog ' .. FIRST
assert_equal(EXTERNAL, expand('%:p'))
execute 'edit ' .. fnameescape(MAIN)
g:simpleremote_workspace = {kind: 'ssh', root: '/workspace'}
assert_false(g:VimrcTaskResults(false, string(FIRST)))
assert_match('本地文件', execute('VimrcTaskRerun ' .. FIRST))
assert_false(g:VimrcRerunFailedTask())
unlet g:simpleremote_workspace
g:vimrc_remote_workspace = {kind: 'ssh', root: ROOT}
assert_match('本地文件', execute('VimrcTaskRerun ' .. FIRST))
assert_equal([], getcompletion('VimrcTaskRerun ', 'cmdline'))
unlet g:vimrc_remote_workspace
assert_true(g:VimrcTaskState().has_history)
# Equal text after joining with spaces does not mean equal argument lists.
g:vimrc_tasks[ROOT].split = ['printf', '%s', 'A B', 'C']
const SPLIT_ID = Run('split')
g:vimrc_tasks[ROOT].split = ['printf', '%s', 'A', 'B C']
assert_false(g:VimrcTaskState().can_rerun)
assert_match('没有可重跑', execute('VimrcTaskRerun ' .. SPLIT_ID))
assert_equal(SPLIT_ID, g:VimrcTaskState().id)
# A loaded buffer reached via a symlink takes precedence over disk text.
const LINK = ROOT .. '/alias.ts'
const REAL = ROOT .. '/target.ts'
writefile(['中🙃x'], REAL)
system('ln -s ' .. shellescape(REAL) .. ' ' .. shellescape(LINK))
assert_equal(0, v:shell_error)
execute 'edit ' .. fnameescape(LINK)
setline(1, 'abcx')
g:vimrc_tasks[ROOT].alias = ['printf', '%s\n',
  'alias.ts(1,4): warning TS9000', 'alias.ts(1,4): note: repeated',
  'alias.ts(1,99999999): error: generated']
Run('alias')
VimrcTaskQuickfix
assert_equal([4, 4, 1], mapnew(getqflist(), (_, row) => row.col))
assert_equal(['中🙃x'], readfile(REAL))
cclose
for i in range(8)
  Run('quiet')
endfor
assert_equal(8, len(getcompletion('VimrcTaskLog ', 'cmdline')))
assert_false(g:VimrcTaskResults(true, string(FIRST)), 'evicted IDs cannot alias new tasks')
assert_match('没有可重跑', execute('VimrcTaskRerun ' .. FIRST))
assert_equal(8, len(getcompletion('VimrcTaskRerun ', 'cmdline')))
assert_equal(['first', 'second'], readfile(MAIN))
delete(DIR, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
