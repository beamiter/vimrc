" Statusline rendering stays cache-only, even with a sibling on runtimepath.
set nocompatible encoding=utf-8 nomore
let s:root = fnamemodify(expand('<sfile>'), ':p:h:h:h')
let s:dir = tempname()
call mkdir(s:dir .. '/autoload', 'p')
execute 'set runtimepath^=' .. fnameescape(s:root)
execute 'set runtimepath^=' .. fnameescape(s:dir)
let g:simpleline_git_enabled = 0
let g:simpleline_auto_enable = 0
let g:simpleline_nerdfont = 0
let g:requests = []
call writefile(['let g:provider_loaded = 1',
      \ 'function! simpletreesitter#BreadcrumbParts(winid) abort',
      \ '  call add(g:requests, a:winid)',
      \ '  if exists("g:provider_error") | throw "no parser" | endif',
      \ '  return g:parts',
      \ 'endfunction'], s:dir .. '/autoload/simpletreesitter.vim')
try
  runtime plugin/simpleline.vim
  SimpleLine
  set columns=160 laststatus=3
  call assert_notequal(-1, index(simpleline#SegmentNames(), 'breadcrumb'))
  call assert_notmatch('SimpleLineBreadcrumb', simpleline#ActiveStatusline())
  call assert_false(exists('g:provider_loaded'), 'redraw must not load a provider')
  runtime autoload/simpletreesitter.vim
  let g:parts = ['控制器', '读取']
  call assert_match('%f.*%#SimpleLineBreadcrumb# 控制器 > 读取 %=', simpleline#ActiveStatusline())
  call assert_equal([win_getid()], g:requests)

  let g:simpleline_sections = {'left': ['breadcrumb'], 'right': []}
  let s:prefix = '%#SimpleLineBreadcrumb# '
  let g:parts = ['Sample', "100%\t%{1+1}"]
  let g:simpletreesitter_breadcrumb_separator = ' % '
  call assert_equal(s:prefix .. 'Sample %% 100%%^I%%{1+1} %=', simpleline#ActiveStatusline())
  unlet g:simpletreesitter_breadcrumb_separator
  let g:simpleline_breadcrumb_width = 8
  let g:parts = ['外层命名空间', '控制器', '更新']
  call assert_equal(s:prefix .. '更新 %=', simpleline#ActiveStatusline())
  let g:parts = ["宽e\u0301字符测试" .. repeat('a', 100000)]
  call assert_equal(s:prefix .. "宽e\u0301字符… %=", simpleline#ActiveStatusline())
  set ambiwidth=double
  call assert_equal(s:prefix .. "宽e\u0301字符~ %=", simpleline#ActiveStatusline())
  set ambiwidth=single
  let g:simpleline_breadcrumb_width = 1000
  let g:parts = [repeat('x', 1000)]
  call assert_equal(s:prefix .. repeat('x', 39) .. '… %=', simpleline#ActiveStatusline(),
        \ 'statusline reserves at most a quarter of its cells for scope text')

  let g:requests = []
  let g:simpleline_show_breadcrumb = 0
  call assert_equal('%=', simpleline#ActiveStatusline())
  let g:simpleline_show_breadcrumb = 1
  set laststatus=2
  let g:simpleline_compact_width = 40
  let s:wide = win_getid()
  vertical 24split
  let s:narrow = win_getid()
  call assert_equal('%=', simpleline#ActiveStatusline())
  call assert_equal([], g:requests, 'disabled and compact layouts skip the provider')
  let g:statusline_winid = s:wide
  let g:parts = ['Wide']
  call assert_equal(s:prefix .. 'Wide %=', simpleline#ActiveStatusline())
  call assert_equal([s:wide], g:requests)
  call win_gotoid(s:wide)
  let g:statusline_winid = s:narrow
  call assert_equal('%=', simpleline#ActiveStatusline())
  unlet g:statusline_winid
  only
  for g:parts in [[], [''], [0], {}, v:null]
    call assert_equal('%=', simpleline#ActiveStatusline())
  endfor
  let g:provider_error = 1
  call assert_equal('%=', simpleline#ActiveStatusline())
finally
  SimpleLineDisable
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  for error in v:errors
    echomsg error
  endfor
  cquit
endif
qall!
