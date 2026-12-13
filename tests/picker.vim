set nocompatible encoding=utf-8 hidden nomore
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:real = $SIMPLETERMINAL_TEST_FINDER ==# '1'
let s:dir = tempname()
let g:simplefinder_panel_width = 38
let g:simplefinder_preview = 1
let g:received = {}
let g:started = 0
runtime plugin/simpleterminal.vim
call assert_match('SimpleFinder', execute('SimpleTerminalPick'))
if s:real
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
  runtime plugin/simplefinder.vim
else
  call mkdir(s:dir .. '/autoload', 'p')
  call writefile(['function! simplefinder#Pick(spec) abort',
        \ '  let g:received = deepcopy(a:spec)', 'endfunction'], s:dir .. '/autoload/simplefinder.vim')
  execute 'source ' .. fnameescape(s:dir .. '/autoload/simplefinder.vim')
endif

" Duplicate remote names, real local test jobs. No remote connection.
function! SimpleRemoteTerminalSpec(...) abort
  let g:started += 1
  return {'command': ['sh', '-c', 'echo private-output; exec cat'], 'name': 'remote:project',
        \ 'remote': v:true, 'workspace': {'id': 42, 'kind': 'ssh', 'target': 'fixture', 'root': '/srv/project'}}
endfunction

try
  SimpleTerminalPick
  call assert_equal(0, g:started)
  let s:first = simpleterminal#Run('')
  SimpleTerminalAlias @build
  let s:second = simpleterminal#Run('')
  SimpleTerminalAlias @tests
  let s:qf = getqflist()
  SimpleTerminalPick @build
  if s:real
    call assert_match('@build', getline(4))
    call assert_notmatch('@tests', join(getline(4, '$')))
    let s:preview = join(getbufline(winbufnr(popup_list()[0]), 1, '$'))
    call assert_match('ssh:fixture', s:preview)
    call assert_notmatch('private-output', s:preview)
    call feedkeys("\<C-q>", 'xt')
    call assert_equal(s:qf, getqflist())
    call feedkeys("\<CR>", 'xt')
  else
    call assert_equal('@build', g:received.query)
    call assert_match('@build', g:received.items[0].display)
    call assert_notmatch('private-output', string(g:received.items))
    call g:received.Accept(g:received.items[0], 'edit')
  endif
  call assert_equal(s:first, winbufnr(simpleterminal#State().popup))
  SimpleTerminalHide
  SimpleTerminalPick @tests
  call job_stop(term_getjob(s:second), 'kill')
  for i in range(100)
    if len(simpleterminal#State().sessions) == 1 | break | endif
    sleep 10m
  endfor
  if s:real
    call feedkeys("\<CR>", 'xt')
  else
    call g:received.Accept(g:received.items[1], 'edit')
  endif
  call assert_equal(0, simpleterminal#State().popup, 'stale target never opens its neighbour')
  call assert_equal([s:first], map(simpleterminal#State().sessions, {_, s -> s.bufnr}))
  call assert_equal(2, g:started, 'the picker never spawns a shell')
finally
  SimpleTerminalHide
  for s:session in simpleterminal#State().sessions
    call job_stop(term_getjob(s:session.bufnr), 'kill')
  endfor
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
