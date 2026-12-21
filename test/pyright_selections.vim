" Optional end-to-end gate with the actual daemon, SimpleMulti and Pyright.
set nocompatible encoding=utf-8 hidden nomore noswapfile
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:root)
execute 'set rtp^=' .. fnameescape(s:root .. '/../simplemulti')
let s:workbench = $SIMPLECC_TEST_WORKBENCH ==# '1'
let g:simplecc_daemon_path = s:root .. (s:workbench ? '/lib' : '/target/debug') .. '/simplecc-daemon'
let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
let g:simplecc_auto_install = 0
let g:simplecc_debug = 1
let g:simplemulti_default_mappings = 0
runtime plugin/simplemulti.vim
runtime plugin/simplecc.vim
if s:workbench
  set lines=40 columns=142
  let g:simplegit_auto_enable = 0
  let g:simplegit_line_blame = 0
  let g:simplegit_watch = 0
  let g:simplefinder_preview = 1
  let g:simplefinder_panel_width = 38
  let g:simpleline_auto_enable = 0
  let g:simpleline_git_enabled = 0
  for s:plugin in ['simplegit', 'simplefinder', 'simpletreesitter', 'simplewhichkey', 'simpleline']
    execute 'set runtimepath^=' .. fnameescape(s:root .. '/../' .. s:plugin)
    execute 'runtime plugin/' .. s:plugin .. '.vim'
  endfor
endif
let s:dir = tempname()
call mkdir(s:dir)
let g:simplecc_config_path = s:dir .. '/test.json'
let s:source = ['def first(value):', '    return "中😀", value + value',
      \ '', 'def second(value):', '    return value']
call writefile([json_encode({'languageServers': {'pyright': {
      \ 'command': 'pyright-langserver', 'args': ['--stdio'],
      \ 'filetypes': ['python'], 'rootPatterns': ['pyproject.toml']}}})],
      \ g:simplecc_config_path)
call writefile([], s:dir .. '/pyproject.toml')
call writefile(s:source, s:dir .. '/module.py')
function! s:Wait(condition) abort
  let started = reltime()
  while reltimefloat(reltime(started)) < 12.0
    if eval(a:condition) | return 1 | endif
    sleep 20m
  endwhile
  return 0
endfunction
try
  call assert_true(executable('pyright-langserver'), 'pyright-langserver is required')
  execute 'lcd ' .. fnameescape(s:dir)
  if s:workbench
    unlet! $GIT_DIR $GIT_COMMON_DIR $GIT_INDEX_FILE $GIT_WORK_TREE
    let s:git = 'git -C ' .. shellescape(s:dir) .. ' '
    call system(s:git .. 'init -q && ' .. s:git .. 'add -- module.py')
    if v:shell_error | throw 'cannot initialize fixture repository' | endif
    let s:index = system(s:git .. 'write-tree')
    SimpleGitEnable
    SimpleLine
  endif
  edit module.py
  let s:origin = [win_getid(), bufnr()]
  setlocal filetype=python
  call cursor(2, match(getline(2), 'value') + 1)
  SimpleCCStart
  if !s:Wait("simplecc#WorkbenchSupports('document_highlight')")
    throw 'pyright did not start'
  endif
  if !s:workbench
    call assert_true(simplecc#WorkbenchSupports('workspace_symbol'))
    SimpleCCWorkspaceSymbolLive :function second
    " Pyright may advertise workspaceSymbolProvider before indexing the project.
    let s:start = reltime()
    while reltimefloat(reltime(s:start)) < 12.0
      sleep 200m
      let s:rows = getbufline(winbufnr(popup_list()[0]), 2, '$')
      if join(s:rows[1:]) =~# 'second'
        break
      endif
      if s:rows[0] =~# 'No results'
        call feedkeys("\<C-r>", 'xt')
      endif
    endwhile
    call assert_match('\[Function\] second', join(s:rows[1:]))
    call feedkeys("\<CR>", 'xt')
    call assert_equal(s:origin + [4], [win_getid(), bufnr(), line('.')])
    call feedkeys("\<C-o>", 'xt')
    call assert_equal(s:origin + [2], [win_getid(), bufnr(), line('.')])
  endif
  if s:workbench
    SimpleWhichKeySearch 选择引用
    call feedkeys("\<CR>", 'xt')
  else
    SimpleCCSelectReferences
  endif
  if !s:Wait("!empty(simplemulti#Summary())")
    throw 'selection was not delivered'
  endif
  call assert_equal(3, simplemulti#Summary().count)
  call assert_equal([1, 2], simplemulti#SelectionLines())
  call assert_equal([], getqflist())
  if s:workbench
    call assert_match(' SEL 2/3 ', simpleline#ActiveStatusline())
    SimpleWhichKeySearch 批量替换
    call feedkeys("\<CR>local_value\<CR>", 'xt')
    doautocmd <nomodeline> TextChanged
  else
    SimpleMultiReplace local_value
  endif
  call assert_equal(['def first(local_value):', '    return "中😀", local_value + local_value']
        \ + s:source[2:], getline(1, '$'))
  call assert_equal(s:source, readfile('module.py'))
  if s:workbench
    SimpleWhichKeySearch 变更块
    call feedkeys("\<CR>", 'xt')
    if !s:Wait("bufname() ==# 'SimpleFinder' && !empty(popup_list())")
      throw 'Git hunk preview was not delivered'
    endif
    let s:preview = getbufline(winbufnr(popup_list()[0]), 1, '$')
    call assert_true(index(s:preview, '+def first(local_value):') >= 0, string(s:preview))
    call assert_true(index(s:preview, '-def first(value):') >= 0, string(s:preview))
    call feedkeys("\<Esc>", 'xt')
    call assert_equal(s:origin, [win_getid(), bufnr()])
    TsHlPickSymbol second
    if !s:Wait("bufname() ==# 'SimpleFinder' && getline(4) =~# 'second'")
      throw 'document symbol was not delivered'
    endif
    call feedkeys("\<CR>", 'xt')
    call assert_equal(s:origin + [4], [win_getid(), bufnr(), line('.')])
    call assert_equal(s:index, system(s:git .. 'write-tree'))
  endif
  silent undo
  doautocmd <nomodeline> TextChanged
  call assert_false(&modified)
  call assert_equal({}, simplemulti#Summary())
  call assert_equal([], getqflist())
  call assert_equal(s:source, readfile('module.py'))
  call assert_equal(s:source, getline(1, '$'))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception .. ' ' .. execute('messages'))
finally
  call simplecc#Stop()
  if s:workbench
    call simpletreesitter#Disable()
    SimpleGitDisable
  endif
  execute 'lcd ' .. fnameescape(s:root)
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
