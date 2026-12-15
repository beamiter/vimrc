" Optional test with all 21 sibling checkouts. Exercise the real key table,
" SimpleFinder filter and the public actions documented in :help simple-workbench.
set nocompatible encoding=utf-8 hidden nomore noswapfile
set lines=36 columns=132
let s:home = fnamemodify(resolve(expand('<sfile>:p')), ':h:h:h')
let g:simpleplug_auto_install = 0
let g:simplecc_auto_start = 0
let g:simplecc_auto_install = 0
let g:simpleclipboard_daemon_enabled = 0
let g:simpleclipboard_auto_copy = 0
let g:simplegit_auto_enable = 0
let g:simpleline_auto_enable = 0
let g:simplemarkdown_auto_open = 0
let g:simpleminimap_auto_open = 0
let g:simpletreesitter_auto_enable_filetypes = []
let g:simplefinder_preview = 1
" Some Vim builds still lay out the first Ex-mode split at 80 columns.
let g:simplefinder_panel_width = 40
let s:actions = [
      \ ['simplecc', '选择引用', 'simplecc-select-references'],
      \ ['simpleclipboard', '复制选区到剪贴板', 'SimpleCopySelections'],
      \ ['simplecomment', '注释选区', 'simplecomment-selections'],
      \ ['simpleedit', '上移行', 'simpleedit-move-up'],
      \ ['simpleeditorconfig', '缩进来源', 'simpleeditorconfig-explain'],
      \ ['simplefinder', '快速打开', 'simplefinder-files'],
      \ ['simplegit', '变更块', 'simplegit-pick-hunk'],
      \ ['simpleline', '选择缓冲区', 'simpleline-buffer-pick'],
      \ ['simplemarkdown', '查找待办', 'simplemarkdown-pick-task'],
      \ ['simpleminimap', '小地图', 'simpleminimap-toggle'],
      \ ['simplemotion', '跳转选区', 'simplemotion-selections'],
      \ ['simplemulti', '正则多选', 'simplemulti-search'],
      \ ['simplepairs', '包围选区', 'simplepairs-surround'],
      \ ['simpleplug', '插件源码', 'simpleplug-browse'],
      \ ['simplepreview', '构建输出', 'simplepreview-find-log'],
      \ ['simpleremote', '远程缓冲区', 'simpleremote-buffers'],
      \ ['simplestartify', '最近项目', 'simplestartify-projects'],
      \ ['simpleterminal', '终端会话', 'simpleterminal-pick'],
      \ ['simpletree', '搜索书签', 'simpletree-pick-bookmark'],
      \ ['simpletreesitter', '文档符号', 'simpletreesitter-pick-symbol'],
      \ ]
let s:plugins = map(copy(s:actions), {_, row -> row[0]}) + ['simplewhichkey']
try
  for s:plugin in s:plugins
    let s:repo = s:home .. '/' .. s:plugin
    if !filereadable(s:repo .. '/plugin/' .. s:plugin .. '.vim')
      throw 'Missing sibling checkout ' .. s:repo
    endif
    execute 'set runtimepath^=' .. fnameescape(s:repo)
  endfor
  for s:plugin in s:plugins
    execute 'runtime plugin/' .. s:plugin .. '.vim'
  endfor
  let s:original = ['id=12 id=345', '保留 99', 'id=6']
  call setline(1, s:original)
  let &l:undolevels = &l:undolevels
  let s:source = [win_getid(), bufnr(), b:changedtick]
  " Exercise every shipped Normal action with its primary Chinese name,
  " plus the common shorter queries above. Opening and cancelling must
  " never execute any of these mappings.
  let s:checks = copy(s:actions)
  for s:binding in maplist()
    if index(['n', ' '], s:binding.mode) < 0 || s:binding.lhs !~? '^<Plug>(simple'
          \ || s:binding.lhs ==? '<Plug>(simplewhichkey-search)'
      continue
    endif
    let s:name = substitute(s:binding.lhs, '\c^<Plug>(\(.*\))$', '\1', '')
    let s:term = get(split(simplewhichkey#actions#Terms(s:name)), 0, '')
    call assert_match('[一-龥]', s:term, s:name)
    if s:term !=# ''
      call add(s:checks, [s:name, s:term, s:name])
    endif
  endfor
  for [s:plugin, s:query, s:target] in s:checks
    execute 'SimpleWhichKeySearch ' .. s:query
    call assert_equal('SimpleFinder', bufname(), s:plugin)
    call assert_match('run .*source', getline('$'), s:plugin)
    if empty(popup_list())
      call assert_report('No preview for ' .. s:query .. ' ' .. string(getline(1, 5)))
    else
      let s:preview = join(getbufline(winbufnr(popup_list()[0]), 1, '$'), "\n")
      call assert_match('\V<Plug>(' .. s:target .. ')', s:preview, s:query)
    endif
    call feedkeys("\<Esc>", 'xt')
    call assert_equal(s:source, [win_getid(), bufnr(), b:changedtick], s:query)
  endfor
  " Visual-only actions must be discoverable in Chinese too. Cancelling
  " the picker must keep the selection available for the next search.
  call cursor(1, 1)
  execute "normal! Vj\<Esc>"
  for s:binding in maplist()
    if index(['x', 'v', ' '], s:binding.mode) < 0 || s:binding.lhs !~? '^<Plug>(simple'
          \ || s:binding.lhs ==? '<Plug>(simplewhichkey-search)'
      continue
    endif
    let s:name = substitute(s:binding.lhs, '\c^<Plug>(\(.*\))$', '\1', '')
    let s:term = get(split(simplewhichkey#actions#Terms(s:name, 'x')), 0, '')
    call assert_match('[一-龥]', s:term, s:name)
    if s:term !=# ''
      execute 'SimpleWhichKeySearchVisual ' .. s:term
      call assert_equal('SimpleFinder', bufname(), s:name)
      let s:preview = join(getbufline(winbufnr(popup_list()[0]), 1, '$'), "\n")
      call assert_match('\V' .. s:binding.lhs, s:preview, s:term)
      call feedkeys("\<Esc>", 'xt')
      call assert_equal(s:source, [win_getid(), bufnr(), b:changedtick], s:term)
    endif
  endfor
  " Follow the help example through the unbound actions themselves.
  let @/ = 'id=\zs\d\+'
  SimpleWhichKeySearch 正则多选
  call feedkeys("\<CR>", 'xt')
  call assert_equal(['12', '345', '6'], simplemulti#SelectionTexts())
  SimpleWhichKeySearch 批量替换
  call feedkeys("\<CR>0\<CR>", 'xt')
  call assert_equal(['id=0 id=0', '保留 99', 'id=0'], getline(1, '$'))
  silent undo
  call assert_equal(s:original, getline(1, '$'))
  " Replay an actual Visual action with all sibling mappings installed.
  call cursor(1, 1)
  call feedkeys("Vj:SimpleWhichKeySearchVisual simplemulti-search\<CR>\<CR>", 'xt')
  call assert_equal(['12', '345'], simplemulti#SelectionTexts())
  SimpleMultiFilter ^3
  call assert_equal(['345'], simplemulti#SelectionTexts())
  call assert_equal(s:original, getline(1, '$'))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
