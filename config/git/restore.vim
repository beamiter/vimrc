vim9script

# Direct entry points compare the editing buffer on the left with a fixed
# version on the right. Only the edit engine ever changes the original.
const SOURCES = {disk: '磁盘', index: '暂存区', head: 'HEAD'}

def g:VimrcCanRestore(kind: string): bool
  return has_key(SOURCES, kind) && (kind !=# 'disk' || &modified)
    && g:VimrcEditablePreview() && empty(&key) && line('$') < 100000
    && !g:VimrcDocumentActive() && !g:VimrcRenameActive() && !g:VimrcReplaceActive()
enddef

def Source(): list<any>
  return [win_getid(), bufnr(), b:changedtick, expand('%:p'), &modified,
    &filetype, &tabstop, &fileformat, &fileencoding, &bomb, &endofline, &fixendofline]
enddef

def Check(state: dict<any>)
  if Source() !=# state.source || !g:VimrcCanRestore(state.kind)
      || g:VimrcProjectRoot('', true) !=# state.project
      || (state.kind !=# 'disk' && g:VimrcGitRoot(expand('%:p:h')) !=# state.root)
    throw '文件、窗口或编辑选项已变化，请重新预览'
  endif
enddef

def Apply(state: dict<any>, files: list<dict<any>>)
  Check(state)
  var count = g:VimrcApplyDocument(state.project, files, 'restore')
  g:VimrcBatchApplied(count)
enddef

def Show(state: dict<any>, files: list<dict<any>>, label: string): bool
  if empty(files)
    g:VimrcInfo('编辑区正文与' .. SOURCES[state.kind] .. '相同')
    return false
  endif
  var file = files[0]
  if !g:VimrcShowDiff({text: file.before, side: '编辑区', label: &modified ? '未保存' : '当前',
      name: fnamemodify(file.path, ':t')},
      {text: file.after, side: SOURCES[state.kind], label: label, name: state.name})
    return false
  endif
  g:VimrcEnableRestore(files, function(Apply, [state]), false, state.span)
  return true
enddef

def StillHere(state: dict<any>): bool
  return state.source ==# Source() && state.cursor ==# [line('.'), col('.')]
    && mode(1) =~# '^\%(n\|ce\|cv\)$'
enddef

def Dismiss(state: dict<any>)
  var id = state.id
  state.id = 0
  if id > 0
    g:VimrcDismissPreview(id)
  endif
enddef

def Cancel(state: dict<any>, id: number, _: any)
  if state.id == id
    state.id = 0
    if state.reading
      g:VimrcStopGitDiff()
    else
      g:VimrcStopRestoreGit()
    endif
  endif
enddef

def Key(id: number, key: string): bool
  if index(['q', "\<Esc>", "\<C-C>"], key) >= 0
    popup_close(id)
  endif
  return true
enddef

def Receive(state: dict<any>, id: string, blobs: dict<any>)
  if !StillHere(state)
    return
  endif
  try
    Check(state)
    var files = g:VimrcRestorePlan(state.project, bufnr(), b:changedtick, blobs[id].text)
    Show(state, files, strpart(id, 0, 8))
  catch
    g:VimrcWarn(v:exception)
  endtry
enddef

def Resolve(state: dict<any>, result: dict<any>)
  if !StillHere(state)
    Dismiss(state)
    return
  endif
  try
    Check(state)
    if has_key(result, 'error')
      throw result.error
    endif
    state.name = result.path
    state.reading = true
    if !g:VimrcGitBlobs(state.root, [result.oid], function(Receive, [state, result.oid]),
        function(Dismiss, [state]))
      Dismiss(state)
    endif
  catch
    Dismiss(state)
    g:VimrcWarn(v:exception)
  endtry
enddef

def g:VimrcRestore(arg: string = '', span: list<number> = []): bool
  var kind = empty(arg) ? 'disk' : tolower(arg)
  if !has_key(SOURCES, kind)
    g:VimrcWarn('可从 disk、index 或 head 恢复正文')
    return false
  elseif !g:VimrcCanRestore(kind)
    g:VimrcWarn(kind ==# 'disk' && !&modified ? '当前文件没有未保存修改'
      : '请关闭已有预览，从可编辑的本地 UTF-8 文件恢复')
    return false
  endif
  g:VimrcStopRestoreGit()
  g:VimrcStopGitDiff()
  var path = expand('%:p')
  var state = {kind: kind, project: g:VimrcProjectRoot('', true), source: Source(), id: 0, reading: false,
    cursor: [line('.'), col('.')], name: fnamemodify(path, ':t'), span: span}
  try
    if line2byte(line('$') + 1) >= 5 * 1024 * 1024 || resolve(path) !=# path
        || getftype(path) !=# 'file' || !filereadable(path) || filewritable(path) != 1
      throw '恢复正文需要可读写的小型普通文件，路径不能经过符号链接'
    endif
    if kind ==# 'disk'
      return Show(state, g:VimrcDiskRestorePlan(state.project, bufnr(), b:changedtick), '')
    endif
    state.root = g:VimrcGitRoot(expand('%:p:h'))
    if empty(state.root) || !executable('git')
      throw '需要本地 Git 仓库和 git 命令'
    endif
    # While Git is resolving the target, q must cancel this preview rather
    # than start recording a macro in the still-focused editing window.
    if has('popupwin')
      state.id = popup_create([' 正在读取' .. SOURCES[kind] .. '…  q / Esc 取消 '],
        {filter: Key, callback: function(Cancel, [state]), mapping: false, wrap: false})
      setwinvar(state.id, 'vimrc_restore', true)
    endif
    g:VimrcRestoreGit(state.root, path, kind, function(Resolve, [state]), function(Dismiss, [state]))
    return true
  catch
    Dismiss(state)
    g:VimrcWarn(v:exception)
    return false
  endtry
enddef

def Complete(lead: string, _: string, _: number): list<string>
  return filter(['disk', 'index', 'head'], (_, name) => stridx(name, tolower(lead)) == 0)
enddef

def g:VimrcRestoreVisual(kind: string)
  var rows = [line('v'), line('.')]
  execute "normal! \<Esc>"
  g:VimrcRestore(kind, [min(rows), max(rows)])
enddef

command! -range -nargs=? -complete=customlist,Complete VimrcRestore
  \ call g:VimrcRestore(<q-args>, <range> == 0 ? [] : [<line1>, <line2>])
