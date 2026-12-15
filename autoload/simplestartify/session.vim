vim9script

# Session handling is intentionally small and fail-closed.  Names are always
# basenames inside the configured directory; neither command arguments nor a
# crafted completion value can escape it.

def Notify(message: string, error: bool = false)
  execute error ? 'echohl ErrorMsg' : 'echohl ModeMsg'
  echomsg '[SimpleStartify] ' .. message
  echohl None
enddef

export def Dir(): string
  var configured = get(g:, 'simplestartify_session_dir', '')
  if type(configured) != v:t_string || empty(configured)
    configured = get(g:, 'startify_session_dir', '~/.vim/session')
  endif
  if type(configured) != v:t_string || empty(configured)
    return ''
  endif
  var path = fnamemodify(configured, ':p')
  path = substitute(path, '[\\/]\+$', '', '')
  if empty(path) || path ==# '/' || path !~# '^\%(/\|[A-Za-z]:[\\/]\)'
    return ''
  endif
  return path
enddef

def SafeName(name: string): bool
  return !empty(name)
        \ && name !=# '.'
        \ && name !=# '..'
        \ && name !~# '^\.simplestartify-'
        \ && name !~# '[/\\\r\n]'
        \ && fnamemodify(name, ':t') ==# name
enddef

export def Path(name: string): string
  if !SafeName(name)
    return ''
  endif
  var directory = Dir()
  if empty(directory)
    return ''
  endif
  var path = fnamemodify(directory .. '/' .. name, ':p')
  return fnamemodify(path, ':h') ==# directory ? path : ''
enddef

def ByNewest(left: dict<any>, right: dict<any>): number
  if left.time != right.time
    return left.time > right.time ? -1 : 1
  endif
  return left.name ==# right.name ? 0 : (left.name <# right.name ? -1 : 1)
enddef

# The last answer List() gave, and the directory and directory timestamp it was
# true for.  Completion is why this exists: :SSave, :SLoad and :SDelete all
# complete from here, so every <Tab> used to glob the directory and stat every
# file in it - measured 3.8 ms per keypress at 500 sessions - and a dashboard
# draw pays the same walk again.  Creating, renaming and deleting a file all
# change the directory's own mtime, so that one stat is enough to know whether
# the walk can be skipped.  What a cached answer can lag behind is the *order*
# of names, not the set: rewriting a session in place through anything but this
# plugin - which replaces files by rename, and so touches the directory - moves
# it up the list only at the next directory change.
var listed: list<string> = []
var listed_dir = ''
var listed_stamp = -1

def DirectoryEntries(directory: string): list<string>
  # globpath() treats commas as path separators and square brackets as
  # patterns. Listing the literal directory also avoids 'wildignore'.
  var names: list<string>
  try
    names = readdir(directory)
  catch /^Vim\%((\a\+)\)\=:E\%(484\|485\)\>/
    return []
  endtry
  return names
enddef

def Scan(directory: string): list<string>
  var stamped: list<dict<any>> = []
  for name in DirectoryEntries(directory)
    # Name first, because it costs nothing: a hidden temporary or the legacy
    # __LAST__ pointer is out before any syscall is spent on it.
    if name ==# '__LAST__' || name =~# '^\.' || !SafeName(name)
      continue
    endif
    var path = directory .. '/' .. name
    # All three answers come from one pass now, and none of them can be
    # dropped: a directory has a perfectly good mtime, a fifo is "readable"
    # and would block :SLoad forever, and a file with its permissions removed
    # is a session the dashboard would offer and could not open.
    if getftype(path) !=# 'file' || !filereadable(path)
      continue
    endif
    # Decorate, sort, undecorate.  A comparator that calls getftime() itself
    # stats each file about 2*log2(n) times; with a few hundred sessions that is
    # thousands of syscalls per draw, and on a network home directory it is the
    # difference between instant and a visible stall.
    add(stamped, {time: getftime(path), name: name})
  endfor
  sort(stamped, ByNewest)
  return mapnew(stamped, (_, item) => item.name)
enddef

export def List(): list<string>
  var directory = Dir()
  if empty(directory) || !isdirectory(directory)
    return []
  endif
  var stamp = getftime(directory)
  if directory ==# listed_dir && stamp == listed_stamp
    # A copy, because callers filter it: Complete() does exactly that, and
    # handing out the cache itself would let one <Tab> destroy it.
    return copy(listed)
  endif
  listed = Scan(directory)
  listed_dir = directory
  # An answer is only worth remembering once the directory's timestamp can no
  # longer change without changing value.  Directory mtimes have one-second
  # resolution: a scan made in the same second as a write would miss a *second*
  # write made in that same second, and being equal to the stored stamp
  # afterwards, would never notice it.  :SSave twice in a row is exactly that
  # sequence, so a scan that races the clock is used and thrown away.
  listed_stamp = stamp < localtime() ? stamp : -1
  return copy(listed)
enddef

# A crash between "write the temporary" and "rename it into place" leaves a
# hidden file that is deliberately invisible to List() and completion.  That
# is right for the dashboard and wrong for a health check, which is the one
# place the user should be able to see and clean them.
export def TempLeftovers(): list<string>
  var directory = Dir()
  if empty(directory) || !isdirectory(directory)
    return []
  endif
  var prefix = simplestartify#atomic#PREFIX .. 'tmp-'
  var names = filter(DirectoryEntries(directory),
    (_, name) => stridx(name, prefix) == 0 && getftype(directory .. '/' .. name) ==# 'file')
  return mapnew(names, (_, name) => directory .. '/' .. name)
enddef

export def CleanTemporaries(): number
  var removed = 0
  for path in TempLeftovers()
    if delete(path) == 0
      removed += 1
    endif
  endfor
  return removed
enddef

export def LastPointerInfo(): dict<any>
  var pointer = LastPointer()
  var info = {path: pointer, type: getftype(pointer), name: '', readable: false}
  if info.type ==# 'file' && filereadable(pointer)
    var lines = readfile(pointer, '', 1)
    if !empty(lines) && SafeName(lines[0])
      info.name = lines[0]
      info.readable = filereadable(Path(lines[0]))
    endif
  endif
  return info
enddef

export def LegacyLastType(): string
  var legacy = Path('__LAST__')
  return empty(legacy) ? '' : getftype(legacy)
enddef

export def Complete(lead: string, _line: string, _position: number): list<string>
  return filter(List(), (_, name) => stridx(name, lead) == 0)
enddef

def EnsureDir(): bool
  var directory = Dir()
  if empty(directory)
    Notify('invalid session directory', true)
    return false
  endif
  if !isdirectory(directory)
    try
      mkdir(directory, 'p', 0o700)
    catch
      Notify('cannot create session directory: ' .. directory, true)
      return false
    endtry
  endif
  if filewritable(directory) != 2
    Notify('session directory is not writable: ' .. directory, true)
    return false
  endif
  return true
enddef

def HiddenTemporary(directory: string): string
  # Shared with the recent-files cache so both writers use one reserved
  # namespace; List() below filters exactly that prefix out of the dashboard.
  return simplestartify#atomic#Temporary(directory)
enddef

def LastPointer(): string
  var directory = Dir()
  return empty(directory) ? '' : directory .. '/.simplestartify-last'
enddef

def LastSessionName(): string
  var pointer = LastPointer()
  if getftype(pointer) ==# 'file' && filereadable(pointer)
    var lines = readfile(pointer, '', 1)
    if !empty(lines) && SafeName(lines[0]) && filereadable(Path(lines[0]))
      return lines[0]
    endif
  endif

  # Migrate vim-startify's historical __LAST__ symlink/file without exposing
  # it as a normal dashboard entry.
  var legacy = Path('__LAST__')
  if filereadable(legacy)
    var resolved = resolve(legacy)
    if getftype(legacy) ==# 'link'
          \ && fnamemodify(resolved, ':h') ==# Dir()
          \ && getftype(resolved) ==# 'file'
          \ && filereadable(resolved)
      return fnamemodify(resolved, ':t')
    endif
    return getftype(legacy) ==# 'file' ? '__LAST__' : ''
  endif
  return ''
enddef

def RecordLast(name: string)
  if !SafeName(name) || name ==# '__LAST__' || !filereadable(Path(name))
    return
  endif
  var pointer = LastPointer()
  var pointer_type = getftype(pointer)
  if !empty(pointer_type) && pointer_type !=# 'file'
    Notify('last-session pointer is not a regular file: ' .. pointer, true)
    return
  endif
  if !simplestartify#atomic#Replace([name], pointer)
    Notify('could not update last-session pointer', true)
  endif
enddef

def LeaveDashboard()
  if get(b:, 'simplestartify', 0) != 1
    return
  endif
  var origin = get(b:, 'simplestartify_origin', -1)
  var alternate = bufnr('#')
  var target = origin > 0 && origin != bufnr() && bufexists(origin)
        \ ? origin
        \ : alternate
  if target > 0 && target != bufnr() && bufexists(target)
    execute 'silent keepalt buffer ' .. target
  else
    silent keepalt enew
  endif
enddef

# Exported because the dashboard's quit action needs the same answer: giving
# up a Vim with unsaved work has to name the buffers, not raise E37.
export def ModifiedBuffers(): list<string>
  var names: list<string> = []
  for info in getbufinfo({buflisted: 1})
    if getbufvar(info.bufnr, '&modified')
      var name = bufname(info.bufnr)
      add(names, empty(name) ? '[No Name]' : fnamemodify(name, ':~:.'))
    endif
  endfor
  return names
enddef

def DeleteListedBuffers()
  # :%bdelete uses a line range, not a reliable "all buffers" selector.  Take
  # an explicit snapshot so deleting the current buffer cannot perturb the
  # iteration.
  var numbers = mapnew(getbufinfo({buflisted: 1}), (_, info) => info.bufnr)
  for number in numbers
    if bufexists(number)
      execute 'silent! bdelete! ' .. number
    endif
  endfor
enddef

# Return after finally rather than from every try/catch branch followed by a
# fallback return: newer Vim9 compilers reject that fallback as unreachable.
# The explicit result also keeps this compatible with older Vim9 compilers.
def Snapshot(): string
  var path = tempname() .. '.vim'
  var old_options = &sessionoptions
  var old_session = v:this_session
  var result = ''
  try
    set sessionoptions-=options
    execute 'silent mksession! ' .. fnameescape(path)
    v:this_session = old_session
    result = path
  catch
    v:this_session = old_session
    delete(path)
    Notify('could not prepare session rollback: ' .. v:exception, true)
  finally
    &sessionoptions = old_options
  endtry
  return result
enddef

def EmitUser(name: string)
  if exists('#User#' .. name)
    execute 'doautocmd <nomodeline> User ' .. name
  endif
enddef

def Strings(name: string): list<string>
  var value = get(g:, name, [])
  if type(value) != v:t_list
    return []
  endif
  return filter(mapnew(value, (_, item) => type(item) == v:t_string ? item : ''),
    (_, item) => !empty(item))
enddef

# Serializable means "string() of it sources back": a Funcref, job or channel
# would be written as text Vim cannot read, and the failure would surface only
# when the session is loaded, where it costs the whole restore.
const SAVEABLE_TYPES = [v:t_number, v:t_string, v:t_list, v:t_dict,
  v:t_bool, v:t_float, v:t_none]

# Lines another plugin wants in the session file, asked for at every save.
# The provider is a global function name; one that is not defined in this Vim
# is skipped without a word, which is what lets SimpleRemote's be the default
# in a Vim that does not have SimpleRemote.  One that throws or returns
# something other than a list of strings costs a message, never the save: a
# session missing one plugin's line is worth more than no session.
def ProviderLines(): list<string>
  var out: list<string> = []
  for name in Strings('simplestartify_session_line_providers')
    if name !~# '^g:[A-Za-z_][A-Za-z0-9_]*$' || exists('*' .. name) != 1
      continue
    endif
    var lines: any = []
    try
      lines = call(function(name), [])
    catch
      Notify('session line provider ' .. name .. ' failed: ' .. v:exception, true)
      continue
    endtry
    if type(lines) != v:t_list
      Notify('session line provider ' .. name .. ' did not return a list', true)
      continue
    endif
    for line in lines
      if type(line) == v:t_string
        # One item is one line; an embedded newline would be written as NUL.
        extend(out, split(line, "\n"))
      endif
    endfor
  endfor
  return out
enddef

def ExtraLines(): list<string>
  var out: list<string> = []
  for name in Strings('simplestartify_session_savevars')
    if name !~# '^g:[A-Za-z_][A-Za-z0-9_]*$'
      continue
    endif
    var key = strpart(name, 2)
    if !has_key(g:, key) || index(SAVEABLE_TYPES, type(get(g:, key))) < 0
      continue
    endif
    add(out, printf('let %s = %s', name, string(get(g:, key))))
  endfor
  # Variables, then what the providers add, then the user's own commands, so
  # a savecmd can rely on everything the two lists before it restored.
  extend(out, ProviderLines())
  extend(out, Strings('simplestartify_session_savecmds'))
  return out
enddef

# Fold legacy physical continuation lines into the command before embedding it
# in :execute.  A leading backslash is consumed by the legacy script reader,
# not by :execute's command parser; leaving it in the string turns a valid
# multi-line dictionary/list assignment into E15.
def LogicalLegacyLines(lines: list<string>): list<string>
  var logical: list<string> = []
  for line in lines
    if line =~# '\m^\s*"\\ '
      # Legacy's "\ comment belongs between physical continuation lines; it
      # contributes no text and the next backslash still joins the preceding
      # logical command.
      continue
    elseif line =~# '\m^\s*\\'
      if empty(logical)
        # Preserve the original failure for a stray continuation rather than
        # silently attaching it to an unrelated command.
        add(logical, line)
      else
        # The script reader removes only indentation plus the backslash.  Text
        # after it is exact: `\bar` joins tokens with no space, while `\  bar`
        # deliberately contributes two.
        logical[-1] ..= substitute(line, '\m^\s*\\', '', '')
      endif
    else
      add(logical, line)
    endif
  endfor
  return logical
enddef

# Vim 9.2 writes :mksession files as `vim9script`; older supported Vim builds
# write legacy script.  The public savecmd/provider contract predates that
# change and its lines are legacy Ex (SimpleRemote, for example, returns a
# `let g:...` assignment), which E1126 rejects when appended verbatim to the
# new file.  Old sessions keep the original physical lines exactly; new ones
# execute one normalized block in legacy context, preserving multi-line
# if/for/try bodies and command ordering.
def AppendExtraLines(path: string, lines: list<string>): bool
  if empty(lines)
    return true
  endif
  var head = readfile(path, '', 1)
  var vim9_session = !empty(head) && head[0] ==# 'vim9script'
  if !vim9_session
    return writefile(lines, path, 'as') == 0
  endif
  var wrapper = 'legacy execute '
    .. json_encode(join(LogicalLegacyLines(lines), "\n"))
  return writefile([wrapper], path, 'as') == 0
enddef

def WritePath(path: string): bool
  if empty(path) || !EnsureDir()
    return false
  endif
  LeaveDashboard()
  var temporary = HiddenTemporary(Dir())
  if empty(temporary)
    Notify('could not allocate a session temporary file', true)
    return false
  endif
  var old_options = &sessionoptions
  var old_session = v:this_session
  var saved = false
  try
    # Hooks run around the whole write, but the extra lines are appended to
    # the temporary before the rename, so a session with saved variables is
    # still replaced in one step or not at all.
    EmitUser('SimpleStartifySessionSavePre')
    set sessionoptions-=options
    execute 'silent mksession! ' .. fnameescape(temporary)
    var extra = ExtraLines()
    if !AppendExtraLines(temporary, extra)
      throw 'cannot append session variables to ' .. temporary
    endif
    if rename(temporary, path) != 0
      throw 'cannot replace ' .. path
    endif
    v:this_session = path
    EmitUser('SimpleStartifySessionSavePost')
    saved = true
  catch
    v:this_session = old_session
    delete(temporary)
    Notify('session save failed: ' .. v:exception, true)
  finally
    &sessionoptions = old_options
  endtry
  return saved
enddef

export def Save(bang: bool = false, requested: string = ''): bool
  var name = requested
  if empty(name)
    inputsave()
    try
      name = input('Save session as: ', fnamemodify(v:this_session, ':t'))
    finally
      inputrestore()
    endtry
  endif
  var path = Path(name)
  if empty(path)
    Notify('invalid session name: ' .. string(name), true)
    return false
  endif
  var existing_type = getftype(path)
  if !empty(existing_type)
    if !bang
      Notify('session already exists; use :SSave! to overwrite: ' .. name, true)
      return false
    elseif existing_type !=# 'file'
      Notify('refusing to overwrite non-file session path: ' .. name, true)
      return false
    endif
  endif
  if WritePath(path)
    RecordLast(name)
    Notify('session saved: ' .. name)
    return true
  endif
  return false
enddef

def ManagedCurrentPath(): string
  if empty(v:this_session)
    return ''
  endif
  var directory = Dir()
  var current = fnamemodify(v:this_session, ':p')
  return !empty(directory) && fnamemodify(current, ':h') ==# directory
        \ ? current
        \ : ''
enddef

def PersistCurrent(required: bool = false): bool
  if !required && !get(g:, 'simplestartify_session_persistence', 0)
    return true
  endif
  if empty(v:this_session)
    return true
  endif
  var current = ManagedCurrentPath()
  # An externally sourced session is outside this plugin's write boundary.
  if empty(current)
    return true
  endif
  if getftype(current) !=# 'file' || !filereadable(current)
    Notify('managed session is missing or not a regular file: ' .. current, true)
    return false
  endif
  if filewritable(current) != 1
    Notify('managed session is not writable: ' .. current, true)
    return false
  endif
  return WritePath(current)
enddef

export def Persist(): bool
  return PersistCurrent()
enddef

export def Load(bang: bool = false, requested: string = ''): bool
  var name = requested
  if empty(name) && bang
    name = LastSessionName()
    if empty(name)
      Notify('there is no last session', true)
      return false
    endif
  endif
  if empty(name)
    inputsave()
    try
      name = input('Load session: ', '', 'customlist,simplestartify#session#Complete')
    finally
      inputrestore()
    endtry
  endif
  var path = Path(name)
  var path_type = getftype(path)
  if path_type ==# 'link'
    var resolved = resolve(path)
    if name ==# '__LAST__'
          \ && fnamemodify(resolved, ':h') ==# Dir()
          \ && getftype(resolved) ==# 'file'
          \ && filereadable(resolved)
      path = resolved
      name = fnamemodify(resolved, ':t')
      path_type = 'file'
    endif
  endif
  if empty(path) || path_type !=# 'file' || !filereadable(path)
    Notify('no such session: ' .. string(name), true)
    return false
  endif
  return SourceSession(path, name, bang)
enddef

# Every load goes through here, whichever side of the trust boundary the file
# came from: the modified-buffer refusal, the pre-load persistence write and
# the rollback snapshot are exactly the guarantees an automatically loaded
# Session.vim must not be allowed to skip.
def SourceSession(path: string, name: string, bang: bool): bool
  var modified = ModifiedBuffers()
  if !bang && !empty(modified)
    Notify('modified buffers would be discarded; save them or use :SLoad!: '
      .. join(modified, ', '), true)
    return false
  endif
  if !PersistCurrent(false)
    return false
  endif
  var previous_session = v:this_session
  LeaveDashboard()
  var rollback = Snapshot()
  if empty(rollback)
    return false
  endif
  try
    EmitUser('SimpleStartifySessionLoadPre')
    DeleteListedBuffers()
    execute 'silent source ' .. fnameescape(path)
    v:this_session = path
    # A session outside the configured directory is not this plugin's to
    # remember: bare :SLoad! must never resolve to a file we do not manage.
    if fnamemodify(path, ':h') ==# Dir()
      RecordLast(name)
    endif
  catch
    var failure = v:exception
    try
      DeleteListedBuffers()
      execute 'silent source ' .. fnameescape(rollback)
      v:this_session = previous_session
    catch
      failure ..= '; rollback failed: ' .. v:exception
    endtry
    Notify('session load failed: ' .. failure, true)
    return false
  finally
    delete(rollback)
  endtry
  # The load is final here.  The listeners run outside the try above so a
  # hook that throws - SimpleRemote reconnecting the session's workspace,
  # anything a user registered - is reported, not turned into a rollback of a
  # session that was sourced whole.  A rolled-back load fires neither event:
  # what is on screen is the previous layout, and telling a listener the
  # session it wanted to act on has arrived would be a lie.
  for event in ['SimpleStartifySessionLoaded', 'SimpleStartifySessionLoadPost']
    try
      execute 'silent! doautocmd <nomodeline> User ' .. event
    catch
      Notify('session load hook failed: ' .. v:exception, true)
    endtry
  endfor
  return true
enddef

var autoloading = false

# vim-startify's per-project workflow: a Session.vim in the working directory
# is the project's workspace.  It is loaded through the ordinary path, so
# ManagedCurrentPath() still refuses to rewrite it later - adopting a file
# outside the configured directory is not something a start screen should do
# behind the user's back.
export def Autoload(): bool
  if !get(g:, 'simplestartify_session_autoload', 0) || autoloading
    return false
  endif
  # An active session is the user's current answer to "what am I working on";
  # changing directory must not replace it.
  if !empty(v:this_session)
    return false
  endif
  var path = fnamemodify(getcwd() .. '/Session.vim', ':p')
  if getftype(path) !=# 'file' || !filereadable(path)
    return false
  endif
  var restored = false
  autoloading = true
  try
    restored = SourceSession(path, fnamemodify(path, ':t'), false)
  finally
    autoloading = false
  endtry
  return restored
enddef

export def Delete(bang: bool = false, requested: string = ''): bool
  var name = requested
  if empty(name)
    inputsave()
    try
      name = input('Delete session: ', '', 'customlist,simplestartify#session#Complete')
    finally
      inputrestore()
    endtry
  endif
  var path = Path(name)
  if empty(path) || !filereadable(path)
    Notify('no such session: ' .. string(name), true)
    return false
  endif
  if !bang
    Notify('use :SDelete! to confirm deletion: ' .. name, true)
    return false
  endif
  var was_last = LastSessionName() ==# name
  if delete(path) != 0
    Notify('could not delete session: ' .. name, true)
    return false
  endif
  if fnamemodify(v:this_session, ':p') ==# path
    v:this_session = ''
  endif
  if was_last && getftype(LastPointer()) ==# 'file'
    delete(LastPointer())
  endif
  Notify('session deleted: ' .. name)
  return true
enddef

export def Close(bang: bool = false)
  var modified = ModifiedBuffers()
  if !bang && !empty(modified)
    Notify('modified buffers would be discarded; save them or use :SClose!: '
      .. join(modified, ', '), true)
    return
  endif
  if !PersistCurrent(true)
    Notify('session persistence failed; close aborted', true)
    return
  endif
  v:this_session = ''
  DeleteListedBuffers()
  simplestartify#Open()
enddef
