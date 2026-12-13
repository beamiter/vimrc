" Optional cross-repository gate. Use the installed daemons and real
" mappings, so successful mock callbacks alone cannot satisfy this test.
set nocompatible encoding=utf-8 hidden nomore noswapfile
set lines=40 columns=142
let s:home = fnamemodify(resolve(expand('<sfile>:p')), ':h:h:h')
let s:plugins = ['simplemulti', 'simpleline', 'simpleminimap', 'simplefinder',
      \ 'simplewhichkey', 'simplepairs', 'simplecomment', 'simpleedit', 'simplemotion']
for s:plugin in s:plugins
  execute 'set runtimepath^=' .. fnameescape(s:home .. '/' .. s:plugin)
endfor
let g:simpleline_auto_enable = 0
let g:simpleline_git_enabled = 0
let g:simpleline_nerdfont = 0
let g:simplewhichkey_enable = 0
let g:simplemulti_default_mappings = 0
let g:simplepairs_default_mappings = 0
let g:simplecomment_default_mappings = 0
let g:simpleminimap_debounce = 0
let g:simpleminimap_auto_open = 0
let g:simpleminimap_set_default_mapping = 0
let g:simplefinder_panel_width = 42
let g:simplefinder_preview = 1
let s:dir = tempname()
call mkdir(s:dir)
let g:simplefinder_root = s:dir
let s:lines = map(range(1, 180), {_, n -> printf('line %d', n)})
let s:lines[1] = '中😀target target'
let s:lines[162] = '  target'
call writefile(s:lines, s:dir .. '/sample.txt')
for s:plugin in s:plugins
  execute 'runtime plugin/' .. s:plugin .. '.vim'
endfor

function! s:OverlayCount() abort
  let sessions = values(simpleminimap#DebugStatus().sessions)
  if empty(sessions) || empty(sessions[0].rows)
    return -1
  endif
  return count(values(sessions[0].sign_categories), 'selection')
endfunction

function! s:Wait(condition) abort
  for i in range(400)
    if eval(a:condition)
      return
    endif
    sleep 10m
  endfor
  throw 'Timeout ' .. a:condition .. ' ' .. string(getline(1, 5))
endfunction

try
  execute 'lcd ' .. fnameescape(s:dir)
  edit sample.txt
  let &l:commentstring = '# %s'
  let s:source = win_getid()
  let s:buf = bufnr()
  SimpleLine
  SimpleMinimapOpen
  call s:Wait('s:OverlayCount() == 0')
  call win_gotoid(s:source)
  let s:lists = [getqflist(), getloclist(0)]
  SimpleFinderIGrep target
  call s:Wait("getline(1) =~# 'results' && getline(1) !~# 'searching'")
  call feedkeys("\<C-b>", 'xt')
  call assert_equal([s:source, s:buf], [win_getid(), bufnr()])
  call assert_equal([2, 163], simplemulti#SelectionLines())
  call assert_equal(3, simplemulti#Summary().count)
  call assert_match(' SEL 1/3 ', simpleline#ActiveStatusline())
  call s:Wait('s:OverlayCount() == 2')
  SimpleMultiFocusNext
  call assert_match(' SEL 2/3 ', simpleline#ActiveStatusline())
  let g:simplemotion_keys = 'asdf'
  call feedkeys('a', 'nt')
  SimpleMotionSelections
  call assert_match(' SEL 1/3 ', simpleline#ActiveStatusline())
  call assert_equal([2, 8], getcurpos()[1:2])

  " Find an unbound action, replay it in the source split, then verify both
  " the text change and the async overlay removal in the same Vim session.
  SimpleWhichKeySearch 注释选区
  call assert_match('simplecomment-selections', getline(4))
  call feedkeys("\<CR>", 'xt')
  call assert_equal('# 中😀target target', getline(2))
  call assert_equal('  # target', getline(163))
  call assert_equal('line 162', getline(162))
  call assert_equal({}, simplemulti#Summary())
  call s:Wait('s:OverlayCount() == 0')
  call assert_notmatch(' SEL ', simpleline#ActiveStatusline())
  silent undo
  doautocmd <nomodeline> TextChanged
  call assert_equal(s:lines, getline(1, '$'))
  call cursor(2, 8)
  SimpleMultiAll
  call s:Wait('s:OverlayCount() == 2')
  SimplePairsSurround 「
  call assert_equal('中😀「target」 「target」', getline(2))
  call assert_equal('  「target」', getline(163))
  silent undo
  doautocmd <nomodeline> TextChanged
  call assert_equal(s:lines, getline(1, '$'))
  call assert_equal(s:lists, [getqflist(), getloclist(0)])
  call assert_equal(s:lines, readfile('sample.txt'))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception .. ' ' .. execute('messages'))
finally
  SimpleMinimapClose
  SimpleFinderStop
  SimpleLineDisable
  execute 'lcd ' .. fnameescape(s:home)
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
