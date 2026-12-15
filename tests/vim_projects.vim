set nocompatible encoding=utf-8 hidden nomore lines=42 columns=142
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let s:real = $SIMPLESTARTIFY_TEST_FINDER ==# '1'
let s:tmp = tempname()
let s:repo = s:tmp .. '/outer # repo'
let s:sub = s:repo .. '/inner,项目;one'
let s:one = s:repo .. '/one.txt'
let s:two = s:repo .. '/lib/two.txt'
let s:three = s:sub .. '/three.txt'
let g:simplestartify_auto_open = 0
let g:simplestartify_session_dir = s:tmp .. '/sessions,项目[1]'
let g:simplestartify_mru_file = s:tmp .. '/state/mru'
let g:simplestartify_change_to_vcs_root = 1
let g:simplestartify_session_autoload = 0
let g:simplefinder_panel_width = 45
let g:simplefinder_preview = 1
call mkdir(s:repo .. '/.git', 'p')
call mkdir(s:repo .. '/lib', 'p')
call mkdir(s:sub, 'p')
call writefile(['gitdir: ../.git/modules/sub'], s:sub .. '/.git')
for s:p in [s:one, s:two, s:three, s:tmp .. '/other.txt']
  call writefile(['disk text'], s:p)
endfor
runtime plugin/simplestartify.vim
call assert_match('SimpleFinder', execute('SimpleStartifyProjects'))
call assert_match('SimpleStartifyProjects', maparg('<Plug>(simplestartify-projects)', 'n'))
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
  for s:p in [s:one, s:two, s:three, s:tmp .. '/other.txt']
    execute 'edit ' .. fnameescape(s:p)
  endfor
  call mkdir(g:simplestartify_session_dir, 'p')
  let s:session = g:simplestartify_session_dir .. '/sample'
  call writefile(['let g:session_loaded = 1', 'badd +7 example.txt'], s:session)
  SimpleStartifySessions example.txt
  if s:real
    call assert_match('sample', getline(4))
    call feedkeys("\<Esc>", 'xt')
  else
    call assert_match('sample.*example.txt', g:received.items[0][g:received.key])
    call assert_equal(['sample'], g:received.items[0][g:received.exact_key])
    call assert_match('example.txt', join(g:received.items[0].preview_lines))
    call assert_notmatch('session_loaded', string(g:received))
    call delete(s:session)
    call g:received.Accept(g:received.items[0], 'edit')
  endif
  call assert_false(exists('g:session_loaded'))
  let s:global = getcwd(-1)
  let s:start = getcwd()
  call insert(v:oldfiles, 'remote:///other/project/skip.txt')
  SimpleStartifyProjects outer
  if s:real
    call assert_match('2 results', getline(1))
    call feedkeys("\<Esc>", 'xt')
    " The project is searchable by an earlier filename even when a
    " different project's directory is a fuzzy match for it.
    SimpleStartifyProjects one.txt
    let s:preview = getbufline(winbufnr(popup_list()[0]), 1, '$')
    call assert_match('two.txt.*one.txt', join(s:preview))
    call assert_notmatch('three.txt', join(s:preview))
  else
    call assert_equal('outer', g:received.query)
    call assert_equal([s:sub, s:repo], map(copy(g:received.items), {_, v -> v.root}))
    call assert_equal(['lib/two.txt', 'one.txt'], g:received.items[1].preview_lines[2:])
    call assert_match('one.txt', g:received.items[1][g:received.key])
    call assert_true(index(g:received.items[1][g:received.exact_key], 'one.txt') >= 0)
  endif
  call s:Choose(s:two, 'edit')
  call assert_equal(s:two, expand('%:p'))
  call assert_equal(s:repo, getcwd())
  SimpleStartifyProjects! one.txt
  if s:real
    call assert_match('one.txt', getline(4))
  else
    call assert_equal([s:two, s:three, s:one], map(copy(g:received.items), {_, v -> v.path}))
    call assert_equal('one.txt', g:received.items[2].text)
  endif
  call s:Choose(s:one, 'edit')
  call assert_equal(s:one, expand('%:p'), 'file mode opens an earlier match directly')
  if s:real
    SimpleStartifyProjects! lib/two.txt
    call feedkeys("\<C-q>", 'xt')
    call assert_equal([bufnr(s:two)], map(getqflist(), {_, v -> v.bufnr}))
    call assert_equal('lib/two.txt', getqflist()[0].text)
    cclose
    call assert_equal(s:one, expand('%:p'))
  endif
  execute 'edit ' .. fnameescape(s:two)
  call setline(1, 'unsaved')
  SimpleStartifyProjects two
  call s:Choose(s:two, 'edit')
  call assert_equal('unsaved', getline(1))
  SimpleStartifyProjects inner
  call s:Choose(s:three, 'vsplit')
  call assert_equal(s:three, expand('%:p'))
  call assert_equal(s:sub, getcwd())
  call assert_equal(s:global, getcwd(-1))
  close
  call assert_equal(s:repo, getcwd())
  " A stale picker must not reopen and thereby record a forgotten file.
  call insert(v:oldfiles, s:one)
  SimpleStartifyProjects! one.txt
  call assert_true(simplestartify#mru#Forget(s:one))
  call s:Choose(s:one, 'edit')
  call assert_equal(s:two, expand('%:p'))
  call assert_false(simplestartify#mru#Contains(s:one))
  call assert_equal('unsaved', getline(1))
  SimpleStartifyProjects inner
  call delete(s:sub .. '/.git')
  call s:Choose(s:three, 'edit')
  call assert_equal(s:two, expand('%:p'), 'no fallback to a different project')
  call assert_equal('unsaved', getline(1))
finally
  execute 'lcd ' .. fnameescape(s:root)
  call delete(s:tmp, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
