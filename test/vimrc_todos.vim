vim9script

set nomore nohidden autowriteall
const ROOT = tempname() .. ' 中文'
const OTHER = tempname()
const MAIN = ROOT .. '/main.rs'
const HIDDEN = ROOT .. '/src old/notes.py'
const DISK = ROOT .. '/src old/[a] $HOME:3.go'
mkdir(ROOT .. '/.git', 'p')
mkdir(ROOT .. '/src old', 'p')
mkdir(ROOT .. '/target', 'p')
mkdir(OTHER, 'p')
writefile(['// TODO: ignored'], ROOT .. '/target/skip.js')
writefile(['ignored.rs'], ROOT .. '/.gitignore')
writefile(['// TODO: ignored'], ROOT .. '/ignored.rs')
writefile(['# HACK: elsewhere'], OTHER .. '/notes.py')
writefile(['# FIXME: saved'], HIDDEN)
writefile(['first', '中文 // FIXME(team): disk'], DISK)
writefile(['// TODO: removed'], MAIN)
def Panel(): number
  return get(filter(popup_list(), (_, win) => getwinvar(win, 'vimrc_todos', false)), 0, 0)
enddef

def Wait()
  for i in range(500)
    if popup_getoptions(Panel()).title !~# '搜索中'
      return
    endif
    sleep 10m
  endfor
  assert_report('todo scan did not finish')
enddef

def Rows(): list<string>
  return getbufline(winbufnr(Panel()), 1, '$')
enddef

def Edit(path: string)
  execute 'hide edit ' .. fnameescape(path)
enddef

try
  Edit(OTHER .. '/notes.py')
  Edit(HIDDEN)
  setline(1, '# TODO(lee): 中文')
  var hidden = bufnr()
  Edit(MAIN)
  setline(1, ['ignore TODO in prose', '😀 // FIXME(Lee): unsaved', '    /* NOTE: test */'])
  var source = bufnr()
  var origin = win_getid()
  var initial = getline(1, '$')
  setqflist([{bufnr: source, lnum: 1, text: 'previous'}])
  var qf = getqflist({id: 0}).id
  setloclist(0, [{bufnr: source, lnum: 1, text: 'previous'}])
  var ll = getloclist(0, {id: 0}).id
  @/ = 'untouched'
  feedkeys(g:mapleader .. 'sT', 'xt')
  Wait()
  assert_equal(4, len(Rows()), string(Rows()))
  assert_match('FIXME.*main.rs:2', Rows()[0])
  assert_match('TODO.*notes.py', Rows()[2])
  assert_match('FIXME.*disk', Rows()[3])
  assert_equal(0, bufloaded(DISK))
  assert_equal(qf, getqflist({id: 0}).id)
  assert_equal(ll, getloclist(0, {id: 0}).id)
  feedkeys("@lee", 'xt')
  assert_equal(2, len(Rows()))
  feedkeys(" %", 'xt')
  assert_equal(1, len(Rows()))
  feedkeys("\<CR>", 'xt')
  assert_equal([source, 2, 9], [bufnr(), line('.'), col('.')])
  assert_equal('untouched', @/)
  VimrcGo ^#fixme
  Wait()
  assert_equal(2, len(Rows()))
  feedkeys("\<End>\<C-Q>", 'xt')
  assert_equal(0, Panel())
  var results = getqflist({idx: 0, items: 0, context: 0})
  assert_equal(2, results.idx)
  assert_equal('todos', results.context.vimrc)
  assert_equal(2, len(results.items))
  assert_equal([[8, 13]], results.items[0].user_data.matches)
  assert_equal('previous', getqflist({id: qf, items: 0}).items[0].text)
  assert_equal(ll, getloclist(0, {id: 0}).id)
  assert_equal(origin, win_getid())
  silent! cclose
  VimrcTodos! #todo
  assert_equal(1, len(Rows()))
  setbufline(hidden, 1, '# TODO(Lee): changed')
  feedkeys("\<C-L>", 'xt')
  assert_equal(ll, getloclist(0, {id: 0}).id)
  assert_true(Panel() > 0)
  feedkeys("\<C-R>\<C-L>", 'xt')
  assert_equal('previous', getloclist(0, {id: ll, items: 0}).items[0].text)
  assert_equal(hidden, getloclist(0)[0].bufnr)
  silent! lclose
  VimrcTodos #FIXME disk
  Wait()
  writefile(['first', '中文 // FIXME(team): edit'], DISK)
  feedkeys("\<CR>", 'xt')
  assert_equal(source, bufnr())
  assert_true(Panel() > 0)
  feedkeys("\<C-U>edit\<C-R>", 'xt')
  Wait()
  feedkeys("\<C-V>", 'xt')
  assert_equal([DISK, 2, 11], [expand('%:p'), line('.'), col('.')])
  close
  assert_equal(initial, getline(1, '$'))
  VimrcGo ^#TODO | let g:injected=1
  Wait()
  assert_false(exists('g:injected'))
  feedkeys("\<Esc>", 'xt')
  setlocal bufhidden=wipe
  VimrcTodos! #todo
  feedkeys("\<CR>", 'xt')
  assert_true(Panel() > 0)
  assert_equal(source, bufnr())
  assert_equal(['// TODO: removed'], readfile(MAIN))
  setlocal bufhidden=
  feedkeys("\<Esc>", 'xt')
  execute 'tab sbuffer ' .. hidden
  var existing = win_getid()
  win_gotoid(origin)
  VimrcTodos! #todo
  feedkeys("\<C-V>", 'xt')
  assert_equal(hidden, bufnr())
  assert_notequal(existing, win_getid())
  assert_equal(2, winnr('$'))
  close
  assert_equal(origin, win_getid())
  win_gotoid(existing)
  hide close
  VimrcTodos! #todo
  setbufvar(hidden, 'vimrc_remote_read', {pending: true})
  feedkeys("\<CR>", 'xt')
  assert_equal(source, bufnr())
  assert_true(Panel() > 0)
  VimrcTodos #todo
  Wait()
  assert_match('无匹配', Rows()[0])
  feedkeys("\<Esc>", 'xt')
  setbufvar(hidden, 'vimrc_remote_read', {})
  VimrcTodos! #todo
  var cwd = getcwd()
  execute 'lcd ' .. fnameescape(OTHER)
  feedkeys("\<CR>", 'xt')
  assert_equal(source, bufnr())
  assert_true(Panel() > 0)
  feedkeys("\<Esc>", 'xt')
  execute 'lcd ' .. fnameescape(cwd)
  VimrcTodos
  VimrcTodos! #todo
  sleep 45m
  assert_equal(1, len(Rows()))
  feedkeys("\<CR>", 'xt')
  assert_equal(hidden, bufnr())
  assert_equal(['// TODO: removed'], readfile(MAIN))
  assert_equal(['# FIXME: saved'], readfile(HIDDEN))
  VimrcTodos
  execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
  assert_equal(0, Panel())
  # A binary file can first emit enough text matches to fill the panel.
  # Keep those provisional until rg has reported the binary offset.
  var binary = ROOT .. '/binary.js'
  writefile(repeat(['// TODO: binary ' .. repeat('x', 96)], 1550) + ["\n"], binary)
  VimrcTodos binary.js
  Wait()
  assert_match('无匹配', Rows()[0])
  feedkeys("\<Esc>", 'xt')
  delete(binary)
  setline(1, ['plain TODO // TODO: later', '  HACK!', ' BUGGY', '/** NOTE: doc', ' * XXX',
    '" BUG: vim', '-- FIXME: sql', ' ; TODO: lisp', '# TODOLIST'])
  VimrcTodos! %
  assert_equal(7, len(Rows()), string(Rows()))
  feedkeys("\<CR>", 'xt')
  assert_equal(15, col('.'))
  g:simpleremote_status = 'connecting project'
  assert_equal([], g:VimrcWorkbenchCapabilities(['simple_todos']))
  unlet g:simpleremote_status
  g:simpleremote_workspace = {id: 3}
  assert_false(g:VimrcTodos())
  assert_equal([], g:VimrcWorkbenchCapabilities(['simple_todos']))
finally
  popup_clear()
  set noautowriteall
  delete(ROOT, 'rf')
  delete(OTHER, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qa!
