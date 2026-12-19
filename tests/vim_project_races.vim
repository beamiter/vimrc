vim9script

# Delay the second file so the first result can become stale. No partial
# result may replace the quickfix list between the two replies.
set nocompatible hidden noswapfile nomore
var plugin = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(plugin)
var repo = tempname()
mkdir(repo .. '/.git', 'p')
writefile([repeat('a', 40)], repo .. '/.git/index')
writefile(['edit'], repo .. '/main.txt')
writefile(['new'], repo .. '/first.txt')
writefile(['new'], repo .. '/second.txt')
g:simplegit_auto_enable = 0
g:simplegit_watch = 0
g:simplegit_line_blame = 0
g:simplegit_daemon_path = plugin .. '/tests/simplegit_fake_daemon.py'
$SIMPLEGIT_FAKE_LOG = repo .. '/requests'
$SIMPLEGIT_FAKE_CAPS = 'changed_search'
$SIMPLEGIT_FAKE_STATUS_ROOT = repo
$SIMPLEGIT_FAKE_HUNKS_DELAY_MS = '100'
$SIMPLEGIT_FAKE_STATUS_ENTRIES = json_encode([[
  {xy: '.M', path: 'second.txt'}, {xy: '.M', path: 'first.txt'},
  {xy: 'uUU', path: 'conflict.txt'}, {xy: 'D.', path: 'deleted.txt'}]])
$SIMPLEGIT_FAKE_HUNKS = json_encode([
  {old_start: 1, old_count: 1, new_start: 1, new_count: 1,
    lines: ['@@ -1 +1 @@', '-old', '+new']}])
runtime plugin/simplegit.vim

def Wait(Check: func(): bool)
  for i in range(400)
    if Check()
      return
    endif
    sleep 10m
  endfor
  throw 'timed out ' .. execute('messages')
enddef

def SecondRequests(): number
  return filereadable($SIMPLEGIT_FAKE_LOG)
    ? len(filter(readfile($SIMPLEGIT_FAKE_LOG), (_, line) => line =~# '/second\.txt"')) : 0
enddef

def Begin()
  var previous = SecondRequests()
  SimpleGitProjectHunks
  Wait(() => SecondRequests() > previous)
enddef

try
  execute 'edit ' .. fnameescape(repo .. '/main.txt')
  setqflist([{lnum: 1, text: 'before'}])
  var list = getqflist({id: 0, changedtick: 0})

  Begin()
  writefile(['now'], repo .. '/first.txt')
  Wait(() => execute('messages') =~# 'file changed during review')
  assert_equal(list, getqflist({id: 0, changedtick: 0}))
  writefile(['new'], repo .. '/first.txt')

  Begin()
  writefile([repeat('b', 40)], repo .. '/.git/index')
  Wait(() => execute('messages') =~# 'index changed during review')
  assert_equal(list, getqflist({id: 0, changedtick: 0}))

  Begin()
  setline(1, 'unsaved')
  Wait(() => execute('messages') =~# 'modified buffers changed during review')
  assert_equal(list, getqflist({id: 0, changedtick: 0}))

  Begin()
  setqflist([{lnum: 1, text: 'newer'}])
  Wait(() => execute('messages') =~# 'quickfix changed during review')
  assert_equal('newer', getqflist()[0].text)

  Begin()
  SimpleGitProjectHunks
  Wait(() => len(getqflist()) == 2)
  assert_equal({simplegit: 'project_hunks', root: repo .. '/'}, getqflist({context: 0}).context)
  assert_equal(3, getqflist({nr: '$'}).nr, 'newer review supersedes the entire previous request')
catch
  assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  SimpleGitDisable
  delete(repo, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
