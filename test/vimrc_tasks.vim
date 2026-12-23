vim9script

set nomore
const FIXTURE = tempname()
const PROJECT = FIXTURE .. '/项目 with spaces:colon'
const OTHER = FIXTURE .. '/other'
mkdir(PROJECT .. '/.git', 'p')
mkdir(OTHER .. '/.git', 'p')
const SOURCE = PROJECT .. '/origin.vim'
const TARGET = PROJECT .. '/源 file:one.c'
writefile(['source'], SOURCE)
writefile(['文🙃z', 'second', 'third'], TARGET)
writefile(['outside'], OTHER .. '/other.c')
system('ln -s ' .. shellescape(OTHER) .. ' ' .. shellescape(PROJECT .. '/link'))
assert_equal(0, v:shell_error)
execute 'edit ' .. fnameescape(SOURCE)
setline(1, 'unsaved')
const CWD = getcwd()
const ORIGIN = win_getid()
setqflist([{bufnr: bufnr(), lnum: 1, text: 'existing result'}])
setloclist(0, [{bufnr: bufnr(), lnum: 1, text: 'local result'}])
const QF = getqflist()
const LOC = getloclist(0)

def WaitForTask(phase: string)
  for attempt in range(500)
    if !g:VimrcTaskState().running
      assert_equal(phase, g:VimrcTaskState().phase)
      return
    endif
    sleep 10m
  endfor
  assert_report('timeout waiting for ' .. phase)
  VimrcTaskStop
enddef

def Actions(): list<string>
  return filter(g:VimrcWorkbenchCapabilities(), (_, id) => id =~# '^simple_task_')
enddef

assert_equal([], Actions())
assert_equal('idle', g:VimrcTaskState().phase)
assert_false(g:VimrcTaskState().can_rerun_failed)
assert_false(g:VimrcRerunFailedTask())
assert_equal([], getcompletion('VimrcTaskRerun ', 'cmdline'))
assert_match('尚未运行', execute('VimrcTaskLog'))
assert_match('配置任务', execute('VimrcTask'))
g:vimrc_tasks = []
assert_false(g:VimrcTaskState().configured)
g:vimrc_tasks = {}
g:vimrc_tasks[PROJECT] = {
  shell: 'touch INJECTION', bad: ['true', 42], none: [], 'bad|name': ['true'],
}
assert_equal([], getcompletion('VimrcTask ', 'cmdline'))
assert_equal([], Actions())
assert_match('配置任务', execute('VimrcTask shell'))

# No implicit shell, directory change, file write or quickfix ownership.
const LITERAL = '中文 $(touch INJECTION) ; echo hidden | % # *'
g:vimrc_tasks[PROJECT].check = [
  'sh', '-c', 'pwd; printf "%s\n" "$1"; printf "\033[31mstderr\033[0m\r\n" >&2; printf last',
  'fixture', LITERAL,
]
g:vimrc_tasks[PROJECT].slow = ['sh', '-c', 'echo started; exec sleep 15']
assert_equal(['check', 'slow'], getcompletion('VimrcTask ', 'cmdline'))
assert_equal(['check'], getcompletion('VimrcTask ch', 'cmdline'))
assert_equal(['simple_task_run'], Actions())
assert_equal({phase: 'idle', name: ''}, g:VimrcWorkbenchState().task)
assert_match('未配置', execute('VimrcTask unknown'))
g:simpleremote_status = 'connecting host'
assert_equal([], Actions())
assert_match('本地文件', execute('VimrcTask check'))
unlet g:simpleremote_status
b:vimrc_remote_read = {generation: 7}
assert_equal([], Actions())
assert_match('本地文件', execute('VimrcTask check'))
unlet b:vimrc_remote_read
g:task_events = []
augroup test_task_events
  autocmd!
  autocmd User VimrcWorkbenchChanged call add(g:task_events, g:VimrcTaskState().phase)
augroup END
VimrcTask check
WaitForTask('done')
assert_equal(['running', 'done'], g:task_events)
assert_equal({id: 1, name: 'check', phase: 'done'}, g:VimrcWorkbenchState().task)
autocmd! test_task_events
assert_equal(0, g:VimrcTaskState().exit_code)
assert_equal(PROJECT, g:VimrcTaskState().root)
assert_equal(['simple_task_find', 'simple_task_history', 'simple_task_log', 'simple_task_rerun', 'simple_task_run'], sort(Actions()))
assert_false(filereadable(PROJECT .. '/INJECTION'))
assert_equal(CWD, getcwd())
assert_equal(ORIGIN, win_getid())
assert_true(&modified)
assert_equal(['source'], readfile(SOURCE))
const CHECK_ID = g:VimrcTaskState().id
VimrcTaskLog
assert_equal('nofile', &buftype)
assert_false(&modifiable)
assert_equal([PROJECT, LITERAL, 'stderr', 'last'], getline(2, '$'))
assert_match('done 0', getline(1))
assert_equal(line('$'), line('.'))
var log_id = win_getid()
VimrcTaskLog
assert_equal(log_id, win_getid())
normal q
assert_equal(ORIGIN, win_getid())
VimrcTaskRerun
WaitForTask('done')
assert_equal(QF, getqflist())
assert_equal(LOC, getloclist(0))

# A rerun cannot silently switch commands, even after an in-place mutation.
g:vimrc_tasks[PROJECT].check[2] = 'touch INJECTION'
assert_false(g:VimrcTaskState().can_rerun)
assert_false(g:VimrcStartTask(true))
assert_match('没有可重跑', execute('VimrcTaskRerun'))
assert_match('没有可重跑', execute('VimrcTaskRerun ' .. CHECK_ID))
assert_equal([], getcompletion('VimrcTaskRerun ', 'cmdline'))
assert_false(filereadable(PROJECT .. '/INJECTION'))
execute 'edit ' .. fnameescape(OTHER .. '/other.c')
assert_equal(['simple_task_log'], Actions())
assert_match('没有可重跑', execute('VimrcTaskRerun'))
execute 'edit ' .. fnameescape(SOURCE)

# The log follows live output without stealing focus. Cancellation and a
# replacement task must not be corrupted by late output/exit callbacks.
VimrcTask slow
assert_equal(['simple_task_find', 'simple_task_history', 'simple_task_log', 'simple_task_stop'], sort(Actions()))
assert_match('Task slow', g:VimrcTaskStatusline())
execute 'edit ' .. fnameescape(OTHER .. '/other.c')
assert_equal(['simple_task_log'], Actions())
assert_equal({}, g:VimrcWorkbenchState().task)
try
  g:VimrcWorkbenchAction('simple_task_stop')
  assert_report('another project stopped the running task')
catch /unavailable/
endtry
assert_true(g:VimrcTaskState().running)
execute 'edit ' .. fnameescape(SOURCE)
assert_match('任务运行中', execute('VimrcTask check'))
VimrcTaskLog
var log_buf = bufnr()
win_gotoid(ORIGIN)
for attempt in range(100)
  if getbufline(log_buf, 2) == ['started']
    break
  endif
  sleep 10m
endfor
assert_equal(['started'], getbufline(log_buf, 2))
assert_equal(ORIGIN, win_getid())
g:VimrcWorkbenchAction('simple_task_stop')
assert_equal('cancelled', g:VimrcTaskState().phase)
assert_false(g:VimrcTaskState().can_rerun_failed, 'manual stop is not a failure')
assert_equal('', g:VimrcTaskStatusline())
g:vimrc_tasks[PROJECT].fail = [
  'sh', '-c', 'printf "%s\n" "../other/other.c:1:2: error" "link/other.c:1:2: error" "源 file:one.c:2:4: error"; exit 7',
]
VimrcTask fail
WaitForTask('failed')
sleep 100m
assert_equal(7, g:VimrcTaskState().exit_code)
assert_true(g:VimrcTaskState().can_rerun_failed)
const FAILED_ID = g:VimrcTaskState().id
assert_equal(ORIGIN, win_getid())
assert_match('failed 7', getbufline(log_buf, 1)[0])
assert_equal(['../other/other.c:1:2: error', 'link/other.c:1:2: error', '源 file:one.c:2:4: error'],
  getbufline(log_buf, 2, '$'))
VimrcTaskLog
for location in [2, 3]
  cursor(location, 1)
  execute "normal \<CR>"
  assert_equal(log_buf, bufnr(), 'log must not open paths outside its project')
endfor
cursor(4, 1)
execute "normal \<CR>"
assert_equal(TARGET, expand('%:p'))
assert_equal([2, 4], [line('.'), col('.')])
close
assert_equal(ORIGIN, win_getid())
assert_equal(QF, getqflist())
assert_equal(LOC, getloclist(0))

# Pyright and tsc report columns in UTF-16 code units. A CJK character
# and a non-BMP character together take three units and seven UTF-8 bytes.
g:vimrc_tasks[PROJECT].types = ['printf', '%s\n',
  '  ' .. TARGET .. ':1:4 - error: unknown', '源 file:one.c(1,4): error TS1234']
VimrcTask types
WaitForTask('done')
for location in [2, 3]
  VimrcTaskLog
  cursor(location, 1)
  execute "normal \<CR>"
  assert_equal([1, 8], [line('.'), col('.')])
  close
endfor

# A newer successful run must not redirect the failure shortcut. The log
# remains untrusted text and the rerun leaves source and result lists alone.
assert_equal('types', g:VimrcTaskState().name)
assert_true(g:VimrcTaskState().can_rerun_failed)
assert_true(index(Actions(), 'simple_task_rerun_failed') >= 0)
feedkeys(g:mapleader .. 'tF', 'xt')
WaitForTask('failed')
assert_true(g:VimrcTaskState().id > FAILED_ID)
assert_equal('fail', g:VimrcTaskState().name)
assert_equal(7, g:VimrcTaskState().exit_code)
assert_equal(QF, getqflist())
assert_equal(LOC, getloclist(0))
assert_equal(CWD, getcwd())
assert_equal(ORIGIN, win_getid())
assert_equal(['source'], readfile(SOURCE))

# The newest failure is selected first, even if another older failure would
# still be eligible. Reconfiguring its argv in place cannot run either one.
g:vimrc_tasks[PROJECT].newfail = ['sh', '-c', 'exit 5']
VimrcTask newfail
WaitForTask('failed')
const NEW_FAIL = g:VimrcTaskState().id
g:vimrc_tasks[PROJECT].newfail[2] = 'touch INJECTION'
assert_false(g:VimrcTaskState().can_rerun_failed)
assert_equal(-1, index(Actions(), 'simple_task_rerun_failed'))
assert_false(g:VimrcRerunFailedTask())
assert_equal(NEW_FAIL, g:VimrcTaskState().id)
assert_equal(-1, index(getcompletion('VimrcTaskRerun ', 'cmdline'), string(NEW_FAIL)))
assert_true(index(getcompletion('VimrcTaskRerun ', 'cmdline'), string(FAILED_ID)) >= 0)
remove(g:vimrc_tasks[PROJECT], 'newfail')
assert_false(g:VimrcRerunFailedTask())
assert_false(filereadable(PROJECT .. '/INJECTION'))
g:vimrc_tasks[PROJECT].newfail = ['sh', '-c', 'exit 5']
assert_true(g:VimrcTaskState().can_rerun_failed)
execute 'edit ' .. fnameescape(OTHER .. '/other.c')
g:vimrc_tasks[OTHER] = deepcopy(g:vimrc_tasks[PROJECT])
assert_false(g:VimrcTaskState().can_rerun_failed)
assert_false(g:VimrcRerunFailedTask())
assert_equal([], getcompletion('VimrcTaskRerun ', 'cmdline'))
assert_match('没有可重跑', execute('VimrcTaskRerun ' .. NEW_FAIL))
VimrcTask fail
WaitForTask('failed')
execute 'edit ' .. fnameescape(SOURCE)
assert_false(g:VimrcTaskState().can_rerun)
assert_true(g:VimrcWorkbenchAction('simple_task_rerun_failed'))
WaitForTask('failed')
assert_equal('newfail', g:VimrcTaskState().name)
assert_equal(PROJECT, g:VimrcTaskState().root)
assert_equal(5, g:VimrcTaskState().exit_code)

# Tail retention also works for a single coalesced callback, UTF-8 clipping
# and an oversized final record without a newline.
g:vimrc_tasks[PROJECT].many = [
  'sh', '-c', 'seq 1 5000; printf "%s" "$1"', 'fixture', repeat('文', 4000),
]
VimrcTask many
WaitForTask('done')
VimrcTaskLog
assert_match('截断', getline(1))
assert_equal(1001, line('$'))
assert_equal('4002', getline(2))
assert_equal('5000', getline(1000))
assert_equal(repeat('文', 1024) .. '…', getline('$'))
normal q

g:vimrc_task_timeout = 40
VimrcTask slow
WaitForTask('timeout')
assert_true(g:VimrcTaskState().can_rerun_failed)
const TIMED_OUT = g:VimrcTaskState().id
VimrcTaskRerunFailed
WaitForTask('timeout')
assert_true(g:VimrcTaskState().id > TIMED_OUT)
assert_equal('slow', g:VimrcTaskState().name)
g:vimrc_task_timeout = 10000
VimrcTask slow
assert_false(g:VimrcTaskState().can_rerun_failed)
assert_false(g:VimrcRerunFailedTask())
assert_match('任务运行中', execute('VimrcTaskRerun ' .. TIMED_OUT))
assert_equal([], getcompletion('VimrcTaskRerun ', 'cmdline'))
assert_true(g:VimrcTaskState().running)
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
sleep 100m
assert_equal('cancelled', g:VimrcTaskState().phase)
assert_equal(1, len(autocmd_get({group: 'vimrc_tasks', event: 'VimLeavePre'})))
assert_equal(1, len(filter(copy(g:simpleline_custom_right),
  (_, item) => item.fn ==# 'g:VimrcTaskStatusline')))

# The no-argument task picker must require a deliberate selection.
g:vimrc_tasks[PROJECT] = {quick: ['printf', 'picked']}
feedkeys("0\<CR>", 'nt')
assert_false(g:VimrcWorkbenchAction('simple_task_run'), 'cancelled tasks must not enter palette history')
assert_equal('cancelled', g:VimrcTaskState().phase)
if has('popupwin')
  VimrcActions simple_task_run
  feedkeys("\<CR>1\<CR>", 'xt')
else
  feedkeys("1\<CR>", 'nt')
  VimrcTask
endif
WaitForTask('done')
assert_equal('quick', g:VimrcTaskState().name)
assert_false(filereadable(PROJECT .. '/INJECTION'))
# Closing both pipes does not imply success. Keep waiting for the real
# exit status, and retire any pending exit check when the task is stopped.
g:vimrc_tasks[PROJECT].early = ['sh', '-c', 'exec 1>&- 2>&-; sleep 0.3; exit 9']
VimrcTask early
sleep 140m
assert_true(g:VimrcTaskState().running)
WaitForTask('failed')
assert_equal(9, g:VimrcTaskState().exit_code)
VimrcTask early
sleep 120m
VimrcTaskStop
VimrcTask quick
WaitForTask('done')
sleep 230m
assert_equal(['quick', 'done', 0], [g:VimrcTaskState().name, g:VimrcTaskState().phase, g:VimrcTaskState().exit_code])

g:simpleremote_workspace = {kind: 'ssh', root: PROJECT}
assert_equal(['simple_task_log'], Actions())
assert_match('本地文件', execute('VimrcTask quick'))
unlet g:simpleremote_workspace
enew
file remote://host/project/foo.py
setlocal buftype=acwrite
assert_match('本地文件', execute('VimrcTaskRerun'))
assert_equal([], getcompletion('VimrcTask ', 'cmdline'))
enew!
delete(FIXTURE, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
