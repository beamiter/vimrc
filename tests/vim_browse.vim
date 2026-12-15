set nocompatible encoding=utf-8 hidden nomore lines=42 columns=142
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:real = $SIMPLEPLUG_TEST_FINDER ==# '1'
let s:tmp = tempname()
let s:repo = s:tmp .. '/local # plugin'
let s:rtp = s:repo .. '/editor/vim'
let s:entry = s:rtp .. '/plugin/entry.vim'
let s:doc = s:rtp .. '/doc/setup.txt'
let g:simpleplug_auto_install = 0
let g:simplefinder_panel_width = 40
let g:simplefinder_preview = 1
call mkdir(s:rtp .. '/doc', 'p')
call mkdir(s:rtp .. '/plugin', 'p')
call mkdir(s:rtp .. '/autoload', 'p')
call writefile(['manual text'], s:doc)
call writefile(['let g:should_not_load = 1'], s:entry)
call writefile(['" source'], s:rtp .. '/autoload/tools.vim')
call writefile(['# Readme'], s:repo .. '/README.md')
call writefile(['ignore'], s:tmp .. '/outside.txt')
if has('unix')
  call system('ln -s ' .. shellescape(s:tmp .. '/outside.txt') .. ' ' .. shellescape(s:rtp .. '/doc/escape.txt'))
endif
runtime plugin/simpleplug.vim
call assert_match('SimpleFinder', execute('PlugBrowse'))
if s:real
  execute 'set runtimepath^=' .. fnameescape(s:root .. '/../simplefinder')
  runtime plugin/simplefinder.vim
else
  call mkdir(s:tmp .. '/autoload', 'p')
  call writefile(['function! simplefinder#Pick(spec) abort',
        \ '  let g:received = deepcopy(a:spec)', 'endfunction'], s:tmp .. '/autoload/simplefinder.vim')
  execute 'source ' .. fnameescape(s:tmp .. '/autoload/simplefinder.vim')
endif
function! s:Choose(path, verb) abort
  if s:real
    call feedkeys(a:verb ==# 'vsplit' ? "\<C-v>" : "\<CR>", 'xt')
  else
    let l:item = filter(copy(g:received.items), {_, v -> v.path ==# a:path})[0]
    call g:received.Accept(l:item, a:verb)
  endif
endfunction
try
  call simpleplug#Begin(s:tmp)
  call simpleplug#Plug('fixture/repo', {'dir': s:repo, 'rtp': 'editor/vim',
        \ 'as': 'renamed', 'on': 'LazyTest', 'do': 'fixture-post-hook'})
  call simpleplug#Plug('fixture/missing')
  call simpleplug#End()
  let s:details = execute('PlugInspect renamed')
  call assert_match('waiting', s:details)
  call assert_match('LazyTest', s:details)
  call assert_notmatch('fixture-post-hook', s:details)
  call assert_match('missing', execute('PlugInspect missing'))
  call assert_match('No runtime or dependency issues', execute('PlugInspect! renamed'))
  call assert_match('No matching plugin', execute('PlugInspect! unknown'))
  call assert_false(exists('g:should_not_load'))
  PlugInspect!
  if s:real
    call assert_match('missing', getline(4))
    call assert_notmatch('renamed', join(getline(4, '$')))
    call feedkeys("\<Esc>", 'xt')
  else
    call assert_equal(['missing'], map(copy(g:received.items), {_, v -> v.name}))
  endif
  PlugInspect
  if s:real
    call assert_match('renamed', join(getline(4, '$')))
    call feedkeys("\<Esc>", 'xt')
  else
    call assert_equal(2, len(g:received.items))
    call assert_notmatch('fixture-post-hook', string(g:received))
  endif
  set wildignore=*.vim
  PlugBrowse renamed
  if s:real
    call assert_match('4 results', getline(1))
    call feedkeys("\<Esc>", 'xt')
    PlugBrowse renamed setup
    call assert_match('renamed.*setup.txt', getline(4))
    call assert_match('manual text', join(getbufline(winbufnr(popup_list()[0]), 1, '$')))
  else
    call assert_equal('renamed', g:received.query)
    call assert_equal(4, len(g:received.items))
    call assert_match('renamed.*setup.txt.*lazy', g:received.items[0].display)
    call assert_notmatch('escape.txt\|fixture-post-hook\|fixture/repo', string(g:received.items))
  endif
  call s:Choose(s:doc, 'edit')
  call assert_equal(s:doc, expand('%:p'))
  call setline(1, 'unsaved')
  PlugBrowse setup
  call s:Choose(s:doc, 'edit')
  call assert_equal('unsaved', getline(1))
  PlugBrowse entry
  call s:Choose(s:entry, 'vsplit')
  call assert_equal(s:entry, expand('%:p'))
  call assert_false(exists('g:should_not_load'))
  close
  PlugBrowse entry
  call delete(s:entry)
  call s:Choose(s:entry, 'edit')
  call assert_equal(s:doc, expand('%:p'), 'stale entry')
  call assert_equal('unsaved', getline(1))
  call assert_false(simpleplug#core#IsRunning())
finally
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
