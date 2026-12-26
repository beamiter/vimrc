" Terminal buffer previews follow the window that Enter would select.
set nocompatible encoding=utf-8 nomore noswapfile hidden columns=80 lines=25
scriptencoding utf-8
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(s:root)
let g:simplefinder_terminal_ui = 1
let g:simplefinder_panel_width = 52
let g:simplefinder_preview = 1
runtime plugin/simplefinder.vim
let s:dir = tempname()
call mkdir(s:dir, 'p')

" Emulate JVide's per-editor, tick-validated cursor history.
function! VimrcSavedBufferView(win, number) abort
  if a:win == s:owner && a:number == s:hidden && s:tick == getbufvar(a:number, 'changedtick')
    return {'lnum': 70, 'col': 3}
  endif
  return {}
endfunction

function! s:CheckPreview(address, line, col, bytes) abort
  let id = popup_list()[0]
  call assert_match(a:address, getline(4))
  call assert_match(a:address, popup_getoptions(id).title)
  call assert_true(strdisplaywidth(getline(4)) <= winwidth(0))
  let row = filter(getmatches(id), {_, m -> m.group ==# 'SFinderPreviewLine'})[0].pos1[0]
  call assert_equal(a:line, getbufline(winbufnr(id), row)[0])
  let hit = filter(getmatches(id), {_, m -> m.group ==# 'SFinderMatch'})[0]
  call assert_equal([row, a:col, a:bytes], hit.pos1)
endfunction

try
  execute 'cd ' .. fnameescape(s:dir)
  let s:deep = repeat('目录/', 12) .. '订单[1].txt'
  execute 'edit ' .. fnameescape(s:deep)
  let s:hidden = bufnr()
  call setline(1, map(range(1, 100), {_, n -> printf('中文 %03d', n)}))
  call setline(55, repeat('旧', 100) .. "\t" .. '金额')
  call setline(70, '中文 unsaved')
  let s:tick = b:changedtick
  edit owner.txt
  call setline(1, ['abc', 'DEF'])
  call cursor(2, 2)
  let s:owner = win_getid()
  for g:simplefinder_position in ['left', 'right']
    SimpleFinderBuffers 订单
    call assert_equal(45, winwidth(0))
    call assert_match('^▸  ….*订单\[1\]\.txt 70:4 \[+\]$', getline(4))
    call s:CheckPreview('70:4 \[+\]', '中文 unsaved', 4, 3)
    let s:marks = prop_list(4, {'types': ['sf_match']})
    call assert_equal(['订','单'], map(s:marks, {_, p -> strpart(getline(4), p.col - 1, p.length)}))
    call assert_match('\^D 关闭', getline('$'))
    call feedkeys("\<Esc>", 'xt')
    call assert_equal([s:owner, 2, 2], [win_getid(), line('.'), col('.')])
  endfor
  SimpleFinderBuffers 订单
  call feedkeys("\<Tab>\<C-q>", 'xt')
  call assert_equal([[s:hidden, 0, 0]], map(getqflist(), {_, q -> [q.bufnr, q.lnum, q.col]}))
  cclose
  SimpleFinderBuffers 订单:6:1
  call s:CheckPreview(':6:1', '中文 006', 1, 3)
  call feedkeys("\<Esc>", 'xt')
  execute 'sbuffer ' .. s:hidden
  call cursor(54, 8)
  let s:peer = win_getid()
  call win_gotoid(s:owner)
  SimpleFinderBuffers 订单
  call s:CheckPreview('54:8', '中文 054', 8, 1)
  call win_execute(s:peer, 'call cursor(54, 9)')
  call simplefinder#Reflow()
  call s:CheckPreview('54:9', '中文 054', 9, 1)
  call feedkeys("\<CR>", 'xt')
  call assert_equal([s:peer, 54, 9], [win_getid(), line('.'), col('.')])
  call cursor(55, 302)
  SimpleFinderBuffers 订单
  let s:popup = popup_list()[0]
  let s:hit = filter(getmatches(s:popup), {_, m -> m.group ==# 'SFinderMatch'})[0].pos1
  let s:excerpt = getbufline(winbufnr(s:popup), s:hit[0])[0]
  call assert_match('^…', s:excerpt)
  call assert_equal('金', strpart(s:excerpt, s:hit[1] - 1, s:hit[2]))
  call assert_true(strdisplaywidth(strpart(s:excerpt, 0, s:hit[1] + s:hit[2] - 1)) <= winwidth(s:popup))
  call assert_match('55:302', popup_getoptions(s:popup).title)
  call feedkeys("\<CR>", 'xt')
  call assert_equal([s:peer, 55, 302], [win_getid(), line('.'), col('.')])
  call assert_equal(repeat('旧', 100) .. "\t" .. '金额', getline('.'))
  split
  call cursor(80, 4)
  SimpleFinderBuffers 订单
  call s:CheckPreview('80:4', '中文 080', 4, 3)
  call feedkeys("\<Esc>", 'xt')
  close
  close

  " Remote projections, stale results and disabled integration cannot
  " supply a local position. Never preview another revision under an old row.
  call setbufvar(s:hidden, 'vimrc_remote_read', {'generation': 1})
  SimpleFinderBuffers 订单
  call assert_notmatch('70:4', getline(4))
  call feedkeys("\<Esc>", 'xt')
  call setbufvar(s:hidden, 'vimrc_remote_read', {})
  SimpleFinderBuffers 订单
  call s:CheckPreview('70:4', '中文 unsaved', 4, 3)
  call setbufline(s:hidden, 70, 'changed')
  call simplefinder#Reflow()
  call assert_equal([], popup_list())
  call assert_notmatch('70:4', getline(4))
  call feedkeys("\<CR>", 'xt')
  call assert_match('Buffer changed', getline('$'))
  call feedkeys("\<Esc>", 'xt')
  SimpleFinderBuffers 订单
  call assert_notmatch('70:4', getline(4))
  call feedkeys("\<Esc>", 'xt')
  let g:simplefinder_terminal_ui = 0
  SimpleFinderBuffers owner
  call assert_equal(52, winwidth(0))
  call assert_notmatch('2:2', getline(4))
  call assert_equal([], popup_list())
  call feedkeys("\<Esc>", 'xt')
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  execute 'cd ' .. fnameescape(s:root)
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
