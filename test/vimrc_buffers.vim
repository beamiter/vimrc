vim9script
set nomore hidden
var root = tempname()
mkdir(root, 'p')
writefile(['first', 'position here'], root .. '/first.txt')
writefile(['second'], root .. '/second.txt')
execute 'edit ' .. fnameescape(root .. '/first.txt')
var first = bufnr()
cursor(2, 4)
split
vsplit
var ids = mapnew(getwininfo(), (_, w) => w.winid)
var layout = winlayout()
var origin = win_getid()
execute 'badd ' .. fnameescape(root .. '/second.txt')
g:VimrcCloseBuffer(first)
assert_equal(ids, mapnew(getwininfo(), (_, w) => w.winid), 'close preserves all split identities')
assert_equal(layout, winlayout(), 'close preserves split geometry')
assert_equal(origin, win_getid(), 'close keeps focus')
assert_equal([], win_findbuf(first))
assert_false(buflisted(first))
assert_true(g:VimrcCanReopenBuffer())
g:VimrcReopenBuffer()
assert_equal(root .. '/first.txt', expand('%:p'))
assert_equal([2, 4], [line('.'), col('.')])
assert_equal(layout, winlayout())
# The terminal tabline must use the same close policy as Space bd. A raw
# :bdelete would collapse a visible split and bypass the reopen history.
execute 'set runtimepath^=' .. fnameescape(g:vimrc_root .. '/runtime')
g:simpletabline_terminal_ui = 1
var close_click = {button: 'm', minwid: bufnr()}
b:vimrc_remote_write_state = {status: 'pending'}
assert_equal(0, simpleline#TablineClick(close_click))
assert_false(g:VimrcCanReopenBuffer())
try
  g:VimrcCloseBuffer()
  assert_report('clean pending remote write must not close')
catch
  assert_match('Remote write pending', v:exception)
endtry
assert_true(buflisted(bufnr()))
assert_equal(layout, winlayout())
unlet b:vimrc_remote_write_state
setline(1, 'modified')
assert_equal(0, simpleline#TablineClick(close_click))
assert_false(g:VimrcCanReopenBuffer())
try
  g:VimrcCloseBuffer()
  assert_report('modified close must be refused')
catch
  assert_match('Unsaved changes', v:exception)
endtry
assert_equal('modified', getline(1))
assert_equal(layout, winlayout())
setlocal nomodified
assert_equal(1, simpleline#TablineClick(close_click))
assert_equal(layout, winlayout())
assert_equal(origin, win_getid())
assert_true(g:VimrcCanReopenBuffer())
g:VimrcReopenBuffer()
assert_equal(root .. '/first.txt', expand('%:p'))
assert_equal([2, 4], [line('.'), col('.')])
only
for info in getbufinfo({buflisted: 1})
  if info.bufnr != bufnr()
    execute 'bdelete ' .. info.bufnr
  endif
endfor
var final_window = win_getid()
g:VimrcCloseBuffer()
assert_equal(final_window, win_getid(), 'last file keeps its window with an empty buffer')
assert_equal('', bufname())
assert_true(buflisted(bufnr()))
execute 'cd ' .. fnameescape(root)
var serial = g:vimrc_closed_buffers[0].serial
try
  g:VimrcReopenBuffer(serial, 'tabnew')
  assert_report('unknown reopen command must be rejected')
catch
  assert_match('普通编辑窗口', v:exception)
endtry
assert_equal([1, final_window, serial], [tabpagenr('$'), win_getid(), g:vimrc_closed_buffers[0].serial])
g:VimrcReopenBuffer()
assert_equal(root .. '/first.txt', expand('%:p'), 'history stores absolute names across cwd changes')
assert_equal([2, 4], [line('.'), col('.')])
execute 'source ' .. fnameescape(g:vimrc_root .. '/config/buffers/buffers.vim')
assert_equal(2, exists(':VimrcCloseBuffer'))
assert_equal(2, exists(':VimrcReopenBuffer'))

# A direct terminal uses this reader from both the tree and closed files.
execute 'source ' .. fnameescape(g:vimrc_root .. '/config/buffers/preview_text.vim')
var path = root .. '/first.txt'
var other = root .. '/草稿[1].txt'
var state = [bufnr('$'), bufnr('#'), winlayout(), winsaveview(), getjumplist()]
writefile(["\ufeff你\ufeff好\r", "second\r"], other)
assert_equal({lines: ["你\ufeff好", 'second'], buf: 0, error: ''}, g:VimrcPreviewText(other))
assert_equal(state, [bufnr('$'), bufnr('#'), winlayout(), winsaveview(), getjumplist()])
setline(2, '尚未保存')
assert_equal(['first', '尚未保存'], g:VimrcPreviewText(path).lines)
assert_equal(['first', 'position here'], readfile(path))
b:vimrc_remote_deferred = {pending: 1}
assert_equal([], g:VimrcPreviewText(path).lines)
unlet b:vimrc_remote_deferred
g:vimrc_remote_workspace = {host: 'test'}
assert_equal([], g:VimrcPreviewText(other).lines)
unlet g:vimrc_remote_workspace
for name in ['.hidden', 'id_ed25519', 'credentials', 'private.pem']
  writefile(['private'], root .. '/' .. name)
  assert_equal([], g:VimrcPreviewText(root .. '/' .. name).lines)
endfor
for item in [['VimCrypt~03!'], ["\xff"], ["has\nnul"], [repeat('x', 16385)],
    repeat(['a'], 20001), repeat([repeat('y', 1024)], 1025)]
  writefile(item, other, 'b')
  var rejected = g:VimrcPreviewText(other)
  assert_false(empty(rejected.error))
  assert_equal([], rejected.lines)
endfor
assert_equal([], g:VimrcPreviewText('remote://server/file.txt').lines)
assert_equal([], g:VimrcPreviewText(root .. '/absent.txt').lines)
assert_true(&modified)
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
