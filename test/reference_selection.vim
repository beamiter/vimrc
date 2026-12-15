" Exercise the real request and late-reply handlers without requiring a
" sibling checkout or a language server. pyright_selections.vim tests both.
set nocompatible encoding=utf-8 hidden nomore noswapfile
" In Ex mode Vim 9.1 can report 'ce' even during a :normal! selection.
" Leave Ex mode so the reply handler sees the interactive selection mode.
if mode(1) ==# 'ce'
  visual
endif
let s:root = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set rtp^=' .. fnameescape(s:root)
let g:simplecc_auto_start = 0
let g:simplecc_no_default_maps = 1
let g:simplecc_daemon_path = '/nonexistent/simplecc-daemon'
runtime plugin/simplecc.vim
runtime autoload/simplecc.vim
let s:sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid
function! s:Call(name, ...) abort
  return call(function(printf('<SNR>%d_%s', s:sid, a:name)), a:000)
endfunction
function! s:Request(kind = '') abort
  call simplecc#SelectReferences(a:kind)
  return getscriptinfo({'sid': s:sid})[0].variables.s_next_id
endfunction
function! s:Reply(id, hits) abort
  call s:Call('OnBackendEvent', {'type': 'documentHighlight', 'id': a:id, 'highlights': a:hits})
endfunction
let s:dir = tempname()
call mkdir(s:dir .. '/autoload', 'p')
call writefile(['function! simplemulti#SelectRanges(items) abort',
      \ '  let g:ranges = deepcopy(a:items)', '  return v:true', 'endfunction'],
      \ s:dir .. '/autoload/simplemulti.vim')
let s:read = {'line': 0, 'character': 3, 'end_line': 0, 'end_character': 8, 'kind': 'read'}
let s:write = {'line': 1, 'character': 0, 'end_line': 1, 'end_character': 5, 'kind': 'write'}
let s:hits = [s:read, s:write, s:read]
function! s:Positions() abort
  return map(copy(g:ranges), {_, i -> [i.lnum, i.col, i.length]})
endfunction

try
  call assert_match('requires SimpleMulti', execute('SimpleCCSelectReferences'))
  call assert_equal(['write'], getcompletion('SimpleCCSelectReferences w', 'cmdline'))
  execute 'source ' .. fnameescape(s:dir .. '/autoload/simplemulti.vim')
  call s:Call('OnBackendEvent', {'type':'initialized'})
  execute 'edit ' .. fnameescape(s:dir .. '/sample.rs')
  setlocal filetype=rust
  call assert_false(simplecc#WorkbenchSupports('linked_editing'))
  let s:server = {'type': 'serverStatus', 'server': 'test', 'status': 'running', 'filetypes': ['rust']}
  call s:Call('OnBackendEvent', s:server)
  call assert_true(simplecc#WorkbenchSupports('linked_editing'), 'old daemon fallback')
  let s:server.capabilities = {'linked_editing': v:false, 'document_highlight': v:true}
  call s:Call('OnBackendEvent', s:server)
  call assert_false(simplecc#WorkbenchSupports('linked_editing'))
  call assert_true(simplecc#WorkbenchSupports('document_highlight'))
  let s:server.capabilities = {'linked_editing': v:true, 'document_highlight': v:false}
  call s:Call('OnBackendEvent', s:server)
  call assert_true(simplecc#WorkbenchSupports('linked_editing'))
  call assert_false(simplecc#WorkbenchSupports('document_highlight'))
  call setline(1, ['中😀alpha', 'alpha = 2', 'other'])
  call cursor(1, 9)
  call setqflist([{'lnum': 3, 'text': 'existing'}])
  let s:quickfix = getqflist()
  let s:tick = b:changedtick
  let g:ranges = []
  let s:old = s:Request()
  let s:new = s:Request()
  call s:Reply(s:old, s:hits)
  call assert_equal([], g:ranges)
  call s:Reply(s:new, s:hits)
  call assert_equal([[1, 8, 5], [2, 1, 5]], s:Positions())
  let g:ranges = []
  call s:Reply(s:new, s:hits)
  call assert_equal([], g:ranges, 'a consumed request must not be replayed')
  call s:Reply(s:Request('read'), s:hits)
  call assert_equal([[1, 8, 5]], s:Positions())
  call s:Reply(s:Request('write'), s:hits)
  call assert_equal([[2, 1, 5]], s:Positions())
  call assert_equal(s:quickfix, getqflist())
  call assert_equal(s:tick, b:changedtick)

  let g:ranges = []
  SimpleCCLinkedEdit
  let s:linked = {'type': 'linkedEditingRange', 'result': {'ranges': s:hits},
        \ 'id': getscriptinfo({'sid': s:sid})[0].variables.s_next_id}
  call s:Call('OnBackendEvent', s:linked)
  call assert_equal([[1, 8, 5], [2, 1, 5]], s:Positions())
  let g:ranges = []
  SimpleCCLinkedEdit
  let s:linked.id = getscriptinfo({'sid': s:sid})[0].variables.s_next_id
  doautocmd User SimpleMultiChanged
  call s:Call('OnBackendEvent', s:linked)
  call assert_equal([], g:ranges)
  SimpleCCLinkedEdit
  let s:linked.id = getscriptinfo({'sid': s:sid})[0].variables.s_next_id
  let s:linked.result = v:null
  call s:Call('OnBackendEvent', s:linked)
  call assert_equal([], g:ranges)
  for s:bad in [[], {}, [s:write], [s:read, {}], [s:read, 'oops'],
        \ [s:read, extend(copy(s:write), {'line': 2, 'end_line': 2})],
        \ [s:read, extend(copy(s:write), {'end_line': 2})],
        \ [s:read, extend(copy(s:write), {'line': 9, 'end_line': 9})],
        \ [extend(copy(s:read), {'character': 2})],
        \ [extend(copy(s:read), {'end_character': 90})]]
    call s:Reply(s:Request(), s:bad)
    call assert_equal([], g:ranges, string(s:bad))
  endfor

  let s:id = s:Request()
  call cursor(1, 8)
  call simplecc#OnCursorMoved()
  call cursor(1, 9)
  call s:Reply(s:id, s:hits)
  call assert_equal([], g:ranges)
  let s:id = s:Request()
  split
  close
  call s:Reply(s:id, s:hits)
  call assert_equal([], g:ranges)
  let s:id = s:Request()
  doautocmd User SimpleMultiChanged
  call s:Reply(s:id, s:hits)
  call assert_equal([], g:ranges)
  " Starting a block or Select-mode selection does not have to move the
  " cursor or change the text. A late server answer cannot replace it.
  for s:keys in ["\<C-v>", 'gh', 'gH']
    let s:id = s:Request()
    execute 'normal! ' .. s:keys
    call assert_true(index(["\<C-v>", 's', 'S'], mode(1)) >= 0, mode(1))
    call s:Reply(s:id, s:hits)
    execute "normal! \<Esc>"
    call assert_equal([], g:ranges, s:keys)
    let g:ranges = []
    call cursor(1, 9)
  endfor
  let s:id = s:Request()
  SimpleCCHighlightClear
  call s:Reply(s:id, s:hits)
  call assert_equal([], g:ranges)
  let s:id = s:Request()
  call s:Call('OnBackendEvent', {'type': 'error', 'id': s:id, 'message': 'failed'})
  call s:Reply(s:id, s:hits)
  call assert_equal([], g:ranges)
  let s:id = s:Request()
  call setline(3, 'edit')
  call s:Reply(s:id, s:hits)
  call assert_equal([], g:ranges)

  " An older selection result must not clear a newer highlight.
  let s:id = s:Request()
  SimpleCCHighlight
  call s:Reply(s:Call('NextId') - 1, [s:read])
  call s:Reply(s:id, s:hits)
  call assert_equal('SimpleCCDocHighlightRead', prop_list(1)[0].type)
  call assert_equal([], g:ranges)
  SimpleCCHighlightClear
  call assert_equal([], prop_list(1))
  let s:text = "e\u0301😀z"
  call assert_equal([0, 1, 1, 2, 2, 2, 2, 4, 5],
        \ map(range(9), {_, i -> simplecc#ByteOffsetToUtf16(s:text, i)}))
  call assert_equal([0, 1, 3, 3, 7, 8, 8],
        \ map(range(7), {_, i -> simplecc#Utf16ToByteOffset(s:text, i)}))
catch
  call assert_report(v:throwpoint .. ' ' .. v:exception)
finally
  call delete(s:dir, 'rf')
endtry
if !empty(v:errors)
  call writefile(v:errors, '/dev/stderr')
  cquit
endif
qa!
