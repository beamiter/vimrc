vim9script

set nomore nohidden autowriteall columns=132 lines=34
const ROOT = tempname()
mkdir(ROOT, 'p')
const LEFT = ROOT .. '/左 | let g:injected=1 | # %.txt'
const RIGHT = ROOT .. '/右 文件.txt'
writefile(['saved left'], LEFT)
writefile(['saved right'], RIGHT)
const IDS = ['simple_compare_select', 'simple_compare_show', 'simple_compare_clear']

def Check(left: list<string>, right: list<string>, wide: bool)
  assert_equal(2, winnr('$'))
  assert_equal(2, tabpagenr('$'))
  assert_equal(wide ? 'row' : 'col', winlayout()[0])
  assert_equal(right, getline(1, '$'))
  assert_match('当前', b:vimrc_diff_label)
  assert_true(&diff && &readonly && !&modifiable && !&buflisted)
  wincmd p
  assert_equal(left, getline(1, '$'))
  assert_match('基准', b:vimrc_diff_label)
  assert_true(&diff && &readonly && !&modifiable && !&buflisted)
  feedkeys('q', 'xt')
  assert_equal(1, tabpagenr('$'))
enddef

try
  execute 'edit ' .. fnameescape(LEFT)
  setline(1, ['原文', 'a😀bc', 'foo', 'bar'])
  setlocal tabstop=3
  var first = bufnr()
  var before = getline(1, '$')
  assert_equal(IDS[: 0], g:VimrcWorkbenchCapabilities(IDS))
  assert_false(g:VimrcCompare(false))
  @/ = 'original'
  setreg('"', 'preserve')
  setreg('a', 'keep')
  setqflist([{bufnr: first, lnum: 1, text: 'previous'}])
  setloclist(0, [{bufnr: first, lnum: 2, text: 'previous'}])
  var lists = [getqflist({id: 0, changedtick: 0}), getloclist(0, {id: 0, changedtick: 0})]
  feedkeys(' fM', 'xt')
  assert_equal(IDS, g:VimrcWorkbenchCapabilities(IDS))
  setline(1, 'after pin')
  tabnew
  assert_equal(IDS[: 0], g:VimrcWorkbenchCapabilities(IDS))
  assert_false(g:VimrcCompare(false))
  tabclose
  execute 'hide edit ' .. fnameescape(RIGHT)
  setlocal tabstop=5
  setline(1, ['当前', 'x😀yz', 'r1', 'r2'])
  cursor(2, 2)
  redraw
  var view = winsaveview()
  var origin = [win_getid(), bufnr(), b:changedtick]
  var after = getline(1, '$')
  feedkeys(' fV', 'xt')
  assert_equal(5, &tabstop)
  assert_equal(3, getbufvar(winbufnr(1), '&tabstop'))
  Check(before, after, true)
  assert_equal(origin, [win_getid(), bufnr(), b:changedtick])
  assert_equal(view, winsaveview())
  assert_equal(['saved left'], readfile(LEFT))
  assert_equal(['saved right'], readfile(RIGHT))
  assert_equal('after pin', getbufline(first, 1)[0])
  assert_false(exists('g:injected'))
  assert_equal(lists, [getqflist({id: 0, changedtick: 0}), getloclist(0, {id: 0, changedtick: 0})])
  :2,3VimrcCompare!
  Check(before, after[1 : 2], false)
  set columns=80
  :3,4VimrcCompareSelect
  :1,2VimrcCompare
  Check(after[2 :], after[: 1], false)
  feedkeys('4GVk fM', 'xt')
  feedkeys('ggVj fV', 'xt')
  Check(after[2 :], after[: 1], false)
  if exists('*getregion')
    feedkeys('2G0lv2l fM', 'xt')
    feedkeys('2G0vl fV', 'xt')
    Check(['😀yz'], ['x😀'], false)
    feedkeys("3G0\<C-V>j fM", 'xt')
    feedkeys("3G0l\<C-V>j fV", 'xt')
    Check(['r', 'r'], ['1', '2'], false)
    for selection in ['inclusive', 'exclusive']
      &selection = selection
      feedkeys("gg0\<C-V>2j$ fM", 'xt')
      feedkeys("gg0\<C-V>$2j fV", 'xt')
      Check(after[: 2], after[: 2], false)
    endfor
    set selection=inclusive
  endif
  assert_equal(['original', 'preserve', 'keep'], [@/, getreg('"'), getreg('a')])
  assert_equal(after, getline(1, '$'))
  assert_true(g:VimrcWorkbenchAction('simple_compare_select'))
  # Rejected captures cannot overwrite the selected baseline.
  b:vimrc_remote_read = {pending: true}
  assert_false(g:VimrcCompare(true))
  assert_equal(['simple_compare_clear'], g:VimrcWorkbenchCapabilities(IDS))
  unlet b:vimrc_remote_read
  b:vimrc_large_file = true
  assert_false(g:VimrcCompare(false))
  unlet b:vimrc_large_file
  setlocal binary
  assert_false(g:VimrcCompare(true))
  setlocal nobinary
  setline(1, repeat('x', 20001))
  assert_false(g:VimrcCompare(true))
  setline(1, 'changed')
  execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
  assert_true(g:VimrcWorkbenchAction('simple_compare_show'))
  Check(after, ['changed'] + after[1 :], false)
  feedkeys(' fX', 'xt')
  assert_equal(IDS[: 0], g:VimrcWorkbenchCapabilities(IDS))
  assert_false(g:VimrcCompare(false))
  assert_equal(['saved right'], readfile(RIGHT))
finally
  set noautowriteall
  delete(ROOT, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qa!
