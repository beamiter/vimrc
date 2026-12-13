vim9script

set nocompatible nomore
set cmdheight=20
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
execute 'source ' .. fnameescape(ROOT .. '/plugin/simpleeditorconfig.vim')

def WaitFor(Cond: func(): bool, timeout: number = 3000): bool
  var waited = 0
  while !Cond() && waited < timeout
    sleep 10m
    waited += 10
  endwhile
  return Cond()
enddef

const BASE = tempname()
mkdir(BASE .. '/src/nested', 'p')
writefile([
  'root = true',
  '',
  '[*]',
  'indent_style = space',
  'indent_size = 4',
  'trim_trailing_whitespace = true',
  'insert_final_newline = true',
  '',
  '[*.py]',
  'indent_size = 2',
  'max_line_length = 88',
], BASE .. '/.editorconfig')
writefile([
  '[*.py]',
  'indent_size = 3',
], BASE .. '/src/.editorconfig')
writefile(['print("ok")  '], BASE .. '/src/nested/main.py')

set nomagic
execute 'edit ' .. fnameescape(BASE .. '/src/nested/main.py')
simpleeditorconfig#Apply(bufnr())
assert_true(&l:expandtab)
assert_equal(3, &l:shiftwidth)
assert_equal(3, &l:softtabstop)
assert_equal(88, &l:textwidth)
assert_equal(2, len(b:simpleeditorconfig_sources))
set magic
simpleeditorconfig#BeforeWrite()
assert_equal('print("ok")', getline(1))

# ---------------------------------------------------------------------------
# Local read/write semantics that have to be in place before BufReadPost.

# A no-BOM UTF-16 file cannot be decoded after the read has happened, and
# Vim's ucs-2 encodings lose surrogate pairs on write.  The configured charset
# must drive the initial read, preserve a non-BMP character and restore the
# user's global detection list immediately afterwards.
mkdir(BASE .. '/utf16', 'p')
writefile([
  'root = true',
  '[*.le]',
  'charset = utf-16le',
  '[*.be]',
  'charset = utf-16be',
], BASE .. '/utf16/.editorconfig')
const UTF16LE = 0z41003DD800DE0A00
const UTF16BE = 0z0041D83DDE00000A
writefile(UTF16LE, BASE .. '/utf16/value.le')
writefile(UTF16BE, BASE .. '/utf16/value.be')
var saved_fileencodings = &g:fileencodings
execute 'edit! ' .. fnameescape(BASE .. '/utf16/value.le')
var utf16le_buf = bufnr()
assert_equal('A😀', getline(1), 'UTF-16LE was decoded after BufReadPost')
assert_equal('utf-16le', &l:fileencoding)
assert_equal('', b:simpleeditorconfig_baseline.fileencoding,
  'the forced decoder leaked into the editor-option baseline')
assert_equal(saved_fileencodings, &g:fileencodings,
  'the UTF-16 read leaked a forced global fileencodings value')
write
assert_equal(UTF16LE, readblob(BASE .. '/utf16/value.le'),
  'UTF-16LE non-BMP text did not round-trip')
execute 'edit! ' .. fnameescape(BASE .. '/utf16/value.be')
assert_equal('A😀', getline(1), 'UTF-16BE was decoded after BufReadPost')
assert_equal('utf-16', &l:fileencoding)
assert_equal(saved_fileencodings, &g:fileencodings)
write
assert_equal(UTF16BE, readblob(BASE .. '/utf16/value.be'),
  'UTF-16BE non-BMP text did not round-trip')

# A later BufReadPre handler can abort the read before BufReadPost gets a
# chance to restore the global candidate list.  The fallback timer must clean
# that path without requiring the failed buffer to be entered again.
writefile(UTF16LE, BASE .. '/utf16/broken.le')
augroup SimpleEditorConfigForcedReadFailure
  autocmd!
  autocmd BufReadPre */broken.le throw 'forced read failure'
augroup END
try
  execute 'edit! ' .. fnameescape(BASE .. '/utf16/broken.le')
catch /forced read failure/
endtry
sleep 10m
assert_equal(saved_fileencodings, &g:fileencodings,
  'a failed BufReadPre leaked the forced global fileencodings value')
augroup SimpleEditorConfigForcedReadFailure
  autocmd!
augroup END

# Nested reads restore in LIFO order.  Asking the outer owner to restore first
# must not overwrite the inner decoder, and stopped fallback timers must not
# later overwrite the fully restored user value.
var utf16be_buf = bufnr(BASE .. '/utf16/value.be')
simpleeditorconfig#BeforeRead(utf16le_buf)
assert_equal('utf-16le', &g:fileencodings)
simpleeditorconfig#BeforeRead(utf16be_buf)
assert_equal('utf-16', &g:fileencodings)
simpleeditorconfig#RestoreReadEncoding(utf16le_buf)
assert_equal('utf-16', &g:fileencodings,
  'an outer restore overwrote the active nested decoder')
simpleeditorconfig#RestoreReadEncoding(utf16be_buf)
assert_equal(saved_fileencodings, &g:fileencodings)
sleep 10m
assert_equal(saved_fileencodings, &g:fileencodings,
  'a stale read-encoding timer overwrote the restored user value')

# Removing charset later restores the option that existed before the forced
# read, not the encoding selected by that forced read itself.
writefile(['root = true', '[*.be]', 'charset = utf-16be'],
  BASE .. '/utf16/.editorconfig')
execute 'buffer ' .. utf16le_buf
simpleeditorconfig#Reload(utf16le_buf)
assert_equal('', &l:fileencoding,
  'removing charset restored the forced decoder instead of the baseline')

# tab_width defaults to a numeric indent_size even when tabs are the indentation
# style.  indent_size = tab in turn resolves through an explicit tab_width.
mkdir(BASE .. '/indent', 'p')
writefile([
  'root = true',
  '[*.tabs]',
  'indent_style = tab',
  'indent_size = 4',
  '[*.tabsize]',
  'indent_style = tab',
  'indent_size = tab',
  'tab_width = 3',
  '[*.editor-tab]',
  'indent_style = tab',
  'indent_size = tab',
], BASE .. '/indent/.editorconfig')
writefile(['payload'], BASE .. '/indent/value.tabs')
writefile(['payload'], BASE .. '/indent/value.tabsize')
writefile(['payload'], BASE .. '/indent/value.editor-tab')
execute 'edit! ' .. fnameescape(BASE .. '/indent/value.tabs')
assert_false(&l:expandtab)
assert_equal([4, 4, 4], [&l:tabstop, &l:shiftwidth, &l:softtabstop],
  'numeric indent_size did not supply the implicit tab_width')
execute 'edit! ' .. fnameescape(BASE .. '/indent/value.tabsize')
assert_equal([3, 3, 3], [&l:tabstop, &l:shiftwidth, &l:softtabstop],
  'indent_size = tab did not inherit tab_width')
g:simpleeditorconfig_enable = 0
execute 'edit! ' .. fnameescape(BASE .. '/indent/value.editor-tab')
setlocal tabstop=6 shiftwidth=2 softtabstop=2
g:simpleeditorconfig_enable = 1
simpleeditorconfig#Apply(bufnr())
assert_equal([6, 6, 6], [&l:tabstop, &l:shiftwidth, &l:softtabstop],
  'indent_size = tab did not fall back to the editor tab size')

# `:` is not an EditorConfig pair delimiter; only the first `=` is.  A valid
# property beside the invalid line proves the section itself still applies.
mkdir(BASE .. '/separator', 'p')
writefile([
  'root = TRUE', '[*.txt]', 'indent_size: 7', 'tab_width = 3',
  'custom = AbC=Right',
], BASE .. '/separator/.editorconfig')
writefile(['payload'], BASE .. '/separator/value.txt')
execute 'edit! ' .. fnameescape(BASE .. '/separator/value.txt')
assert_false(has_key(b:simpleeditorconfig, 'indent_size'),
  'a colon-delimited line was parsed as a property')
assert_equal('3', b:simpleeditorconfig.tab_width)
assert_equal('AbC=Right', b:simpleeditorconfig.custom,
  'the parser lowercased an unknown value or split after its first equals sign')

# Quoted values and whitespace-prefixed inline comments are part of the INI
# grammar; treating `"4"` as a non-number left indent_size unset, and
# `8 # spaces` failed Positive() because of the comment text.
mkdir(BASE .. '/quoted', 'p')
writefile([
  'root = true',
  '[*.txt]',
  'indent_size = "4"',
  'indent_style = "space"',
  'tab_width = 8 # columns',
  'custom = "hash # inside"',
  'also = foo#bar',
], BASE .. '/quoted/.editorconfig')
writefile(['payload'], BASE .. '/quoted/value.txt')
execute 'edit! ' .. fnameescape(BASE .. '/quoted/value.txt')
simpleeditorconfig#Apply(bufnr())
assert_equal('4', b:simpleeditorconfig.indent_size,
  'a quoted indent_size was not unquoted')
assert_equal(4, &l:shiftwidth)
assert_true(&l:expandtab)
assert_equal('8', b:simpleeditorconfig.tab_width,
  'an inline comment was kept as part of the value')
assert_equal('hash # inside', b:simpleeditorconfig.custom)
assert_equal('foo#bar', b:simpleeditorconfig.also,
  'a hash without whitespace was treated as a comment')

# A remote:// buffer without SimpleRemote's dict must not be resolved as a
# local path (cwd/remote://... or ~/.editorconfig).
mkdir(BASE .. '/uri-trap', 'p')
writefile(['root = true', '[*]', 'indent_size = 9'], BASE .. '/uri-trap/.editorconfig')
var saved_cwd = getcwd()
execute 'cd ' .. fnameescape(BASE .. '/uri-trap')
enew!
setlocal buftype=acwrite
silent file remote://workspace/src/main.py
setlocal shiftwidth=6
simpleeditorconfig#Apply(bufnr())
assert_equal(6, &l:shiftwidth,
  'a remote:// buffer without vimrc_remote inherited local EditorConfig')
assert_equal({}, get(b:, 'simpleeditorconfig', {}))
execute 'cd ' .. fnameescape(saved_cwd)
bwipe!

# Health must not say remote reads are available when the user turned them off.
g:simpleeditorconfig_remote = 0
assert_match('remote reads: disabled', execute('SimpleEditorConfigHealth'),
  'Health reported remote reads available while they were disabled')
g:simpleeditorconfig_remote = 1

# Unknown charset and a zero max_line_length must leave those options alone.
mkdir(BASE .. '/charset', 'p')
writefile([
  'root = true', '[*.txt]', 'charset = utf-9', 'max_line_length = 0',
  'indent_size = 2',
], BASE .. '/charset/.editorconfig')
writefile(['payload'], BASE .. '/charset/value.txt')
g:simpleeditorconfig_enable = 0
execute 'edit! ' .. fnameescape(BASE .. '/charset/value.txt')
var prior_enc = &l:fileencoding
setlocal textwidth=42
g:simpleeditorconfig_enable = 1
simpleeditorconfig#Apply(bufnr())
assert_equal(2, &l:shiftwidth)
assert_equal(42, &l:textwidth, 'max_line_length = 0 was applied as a width')
assert_equal(prior_enc, &l:fileencoding, 'an unknown charset changed fileencoding')

# `unset` of indent after a quoted value still works; empty section headers
# match nothing.
mkdir(BASE .. '/emptysec', 'p')
writefile(['root = true', '[]', 'indent_size = 7', '[*]', 'indent_size = 5'],
  BASE .. '/emptysec/.editorconfig')
writefile(['x'], BASE .. '/emptysec/a.txt')
execute 'edit! ' .. fnameescape(BASE .. '/emptysec/a.txt')
simpleeditorconfig#Apply(bufnr())
assert_equal('5', b:simpleeditorconfig.indent_size,
  'an empty [] section overrode later sections')

# false removes an existing final newline on the next write; true must still
# leave an empty file empty.  Unsupported values restore editor defaults.
mkdir(BASE .. '/final-newline', 'p')
writefile([
  'root = true', '[*.txt]', 'insert_final_newline = FALSE',
], BASE .. '/final-newline/.editorconfig')
writefile(['payload'], BASE .. '/final-newline/value.txt')
execute 'edit! ' .. fnameescape(BASE .. '/final-newline/value.txt')
assert_false(&l:fixendofline)
assert_false(&l:endofline)
write
var without_newline = readblob(BASE .. '/final-newline/value.txt')
assert_equal(char2nr('d'), without_newline[-1],
  'insert_final_newline = false left a line terminator on disk')
writefile([
  'root = true', '[*.txt]', 'insert_final_newline = sometimes',
], BASE .. '/final-newline/.editorconfig')
simpleeditorconfig#Reload(bufnr())
assert_true(&l:fixendofline)
assert_true(&l:endofline)
writefile([
  'root = true', '[*.empty]', 'insert_final_newline = true',
], BASE .. '/final-newline/.editorconfig')
writefile([], BASE .. '/final-newline/value.empty')
execute 'edit! ' .. fnameescape(BASE .. '/final-newline/value.empty')
write
assert_equal(0, getfsize(BASE .. '/final-newline/value.empty'),
  'insert_final_newline = true added a newline to an empty file')

# ---------------------------------------------------------------------------
# Virtual-mode remote:// buffers.  g:SimpleRemoteReadFile is stubbed the way
# SimpleRemote answers: (ok, body) with the agent's `not a file: <path>` for a
# missing file, or a synchronous failure and -1 when no workspace is ready.
# The stub answers on the spot unless g:remote_async asks for a timer, so both
# the synchronous and the asynchronous shape of the callback are exercised.
g:remote_editorconfigs = {
  '/workspace/.editorconfig': join([
    'root = true', '[*]', 'indent_style = tab', 'tab_width = 8',
    'trim_trailing_whitespace = true',
  ], "\n"),
  '/workspace/src/.editorconfig': join([
    '[*.py]', 'indent_style = space', 'indent_size = 2',
  ], "\n"),
}
g:remote_editorconfig_reads = []
g:remote_async = false
g:remote_hold = false
g:remote_callbacks = []
g:remote_fail = {}
g:remote_refuse = false
def g:SimpleRemoteReadFile(path: string, Callback: func): number
  add(g:remote_editorconfig_reads, path)
  if g:remote_refuse
    call(Callback, [false, 'remote workspace is not ready'])
    return -1
  endif
  var ok = !!has_key(g:remote_editorconfigs, path)
  var body = ok ? g:remote_editorconfigs[path] : 'not a file: ' .. path
  if has_key(g:remote_fail, path)
    ok = false
    body = g:remote_fail[path]
  endif
  if g:remote_hold
    add(g:remote_callbacks, {path: path, ok: ok, body: body, callback: Callback})
  elseif g:remote_async
    timer_start(5, (_) => call(Callback, [ok, body]))
  else
    call(Callback, [ok, body])
  endif
  return 1
enddef
def g:SimpleRemoteStatusline(): string
  return 'ssh:devbox:workspace@12ms'
enddef

def RemoteBuffer(path: string, ftype: string = 'python'): number
  enew!
  setlocal buftype=acwrite
  execute 'setlocal filetype=' .. ftype
  execute 'silent file remote://' .. path
  b:vimrc_remote = {path: path, uri: 'remote://' .. path, generation: 1}
  return bufnr()
enddef

def FireBufferRead(buf: number)
  g:simpleremote_event = {event: 'SimpleRemoteBufferRead', type: 'buffer-read',
    bufnr: buf, path: getbufvar(buf, 'vimrc_remote').path,
    workspace: copy(g:simpleremote_workspace), status: 'ssh:devbox',
    time: localtime()}
  doautocmd <nomodeline> User SimpleRemoteBufferRead
enddef

def Fire(event: string, payload: dict<any>)
  g:simpleremote_event = extend(copy(payload),
    {event: event, status: 'ssh:devbox', time: localtime()})
  execute 'doautocmd <nomodeline> User ' .. event
enddef

g:simpleremote_workspace = {id: 1, kind: 'ssh', target: 'devbox',
  root: '/workspace', tree_root: '/workspace', local_root: '', mode: 'virtual'}
RemoteBuffer('/workspace/src/lib/main.py')
FireBufferRead(bufnr())
assert_true(&l:expandtab)
assert_equal(2, &l:shiftwidth)
assert_equal(8, &l:tabstop)
assert_equal([
  '/workspace/.editorconfig', '/workspace/src/.editorconfig',
], b:simpleeditorconfig_sources)
assert_equal([['tab', 3, 'overridden'], ['space', 2, 'effective']],
  mapnew(simpleeditorconfig#Trace('indent_style'), (_, r) => [r.value, r.lnum, r.status]))
assert_match('/workspace/src/\.editorconfig:3', execute('SimpleEditorConfigExplain indent_size'))
g:simpleremote_workspace.id = 2
assert_equal([], simpleeditorconfig#Trace(), 'no trace from a previous connection')
g:simpleremote_workspace.id = 1
# Every candidate directory is asked at once, the file's own first, the
# workspace root last, and nothing above the root.
assert_equal([
  '/workspace/src/lib/.editorconfig',
  '/workspace/src/.editorconfig',
  '/workspace/.editorconfig',
], g:remote_editorconfig_reads)

# SimpleRemote fires BufWritePre from its BufWriteCmd, so a remote save runs
# BeforeWrite() like a local one: trim_trailing_whitespace must reach the
# acwrite buffer through the autocmd, not only through a direct call.
setline(1, ['import os   ', 'print(os.name)  '])
doautocmd <nomodeline> BufWritePre
assert_equal(['import os', 'print(os.name)'], getline(1, '$'))
setlocal nomodified

# A second buffer in the same directory is answered from the cache: no reads.
var reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/other.py')
FireBufferRead(bufnr())
assert_equal(reads_before, len(g:remote_editorconfig_reads),
  'cached remote .editorconfig files must not be read again')
assert_equal(2, &l:shiftwidth)
assert_equal([
  '/workspace/.editorconfig', '/workspace/src/.editorconfig',
], b:simpleeditorconfig_sources)

# A deeper file reuses the cached parents and reads only what is new.
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/deep/x.py')
FireBufferRead(bufnr())
assert_equal(['/workspace/src/lib/deep/.editorconfig'],
  g:remote_editorconfig_reads[reads_before :])
assert_equal(2, &l:shiftwidth)

# A lexical prefix is not a workspace child: /workspace2 must never inherit
# /workspace configuration or trigger remote reads for the active workspace.
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace2/src/main.py')
setlocal shiftwidth=6
simpleeditorconfig#Apply(bufnr())
assert_equal(reads_before, len(g:remote_editorconfig_reads))
assert_equal(6, &l:shiftwidth)

# Saving a .editorconfig from a remote:// buffer makes the cached copy stale:
# BufWritePost drops it and the next buffer sees the new contents.
g:remote_editorconfigs['/workspace/src/.editorconfig'] = join([
  '[*.py]', 'indent_style = space', 'indent_size = 3',
], "\n")
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/stale.py')
FireBufferRead(bufnr())
assert_equal(2, &l:shiftwidth, 'the cache is still authoritative until told otherwise')
assert_equal(reads_before, len(g:remote_editorconfig_reads))
RemoteBuffer('/workspace/src/.editorconfig', 'editorconfig')
setline(1, split(g:remote_editorconfigs['/workspace/src/.editorconfig'], "\n"))
setlocal nomodified
doautocmd <nomodeline> BufWritePost
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/fresh.py')
FireBufferRead(bufnr())
assert_equal(3, &l:shiftwidth, 'a saved .editorconfig must be re-read')
assert_true(len(g:remote_editorconfig_reads) > reads_before)

# SimpleRemoteFilesChanged: a change that cannot have touched a .editorconfig
# costs nothing; one naming a .editorconfig, or a directory holding one, drops
# what may be stale.
reads_before = len(g:remote_editorconfig_reads)
Fire('SimpleRemoteFilesChanged', {changes: [
  {path: '/workspace/src/lib/main.py', type: 'changed'}],
  workspace: copy(g:simpleremote_workspace)})
RemoteBuffer('/workspace/src/lib/a.py')
FireBufferRead(bufnr())
assert_equal(reads_before, len(g:remote_editorconfig_reads),
  'an unrelated change must not empty the cache')
reads_before = len(g:remote_editorconfig_reads)
Fire('SimpleRemoteFilesChanged', {changes: [
  {path: '/workspace/src', type: 'deleted'}],
  workspace: copy(g:simpleremote_workspace)})
assert_equal([
  '/workspace/src/lib/.editorconfig', '/workspace/src/.editorconfig',
], g:remote_editorconfig_reads[reads_before :],
  'affected open buffer re-reads entries under the directory and keeps its root')
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/b.py')
FireBufferRead(bufnr())
assert_equal(reads_before, len(g:remote_editorconfig_reads))
Fire('SimpleRemoteFilesChanged', {changes: [
  {path: '/workspace/.editorconfig', type: 'created'}],
  workspace: copy(g:simpleremote_workspace)})
assert_equal(['/workspace/.editorconfig'], g:remote_editorconfig_reads[reads_before :],
  'a .editorconfig event re-reads exactly that path, including a prior miss')
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/c.py')
FireBufferRead(bufnr())
assert_equal(reads_before, len(g:remote_editorconfig_reads))

# SimpleRemoteWorkspaceChanged and SimpleRemoteDisconnected empty the cache.
Fire('SimpleRemoteWorkspaceChanged', {snapshot: copy(g:simpleremote_workspace)})
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/d.py')
FireBufferRead(bufnr())
assert_equal(3, len(g:remote_editorconfig_reads) - reads_before)
Fire('SimpleRemoteDisconnected', {reason: 'reconnect'})
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/e.py')
FireBufferRead(bufnr())
assert_equal(3, len(g:remote_editorconfig_reads) - reads_before)

# :SimpleEditorConfigReload is the user asking for a fresh read.
reads_before = len(g:remote_editorconfig_reads)
SimpleEditorConfigReload
assert_equal(3, len(g:remote_editorconfig_reads) - reads_before)
assert_equal(3, &l:shiftwidth)

# The walk is cut at the first `root = true`, whatever was read above it.
g:remote_editorconfigs['/workspace/src/.editorconfig'] = join([
  'root = true', '[*.py]', 'indent_style = space', 'indent_size = 5',
], "\n")
simpleeditorconfig#ForgetRemote()
RemoteBuffer('/workspace/src/lib/rooted.py')
FireBufferRead(bufnr())
assert_equal(['/workspace/src/.editorconfig'], b:simpleeditorconfig_sources)
assert_equal(5, &l:shiftwidth)
assert_equal(5, &l:tabstop, 'tab_width above the root must not apply')
reads_before = len(g:remote_editorconfig_reads)
var rooted_token = get(b:, 'simpleeditorconfig_token')
Fire('SimpleRemoteFilesChanged', {changes: [
  {path: '/workspace/.editorconfig', type: 'changed'}],
  workspace: copy(g:simpleremote_workspace)})
assert_equal(reads_before, len(g:remote_editorconfig_reads), 'root cut ignores an ancestor change')
assert_equal(rooted_token, get(b:, 'simpleeditorconfig_token'))
# The missing config below the root was cached; creating it must refresh the
# already open buffer, not merely become visible to the next open.
var child_config = '/workspace/src/lib/.editorconfig'
g:remote_editorconfigs[child_config] = "[*.py]\nindent_size = 12"
Fire('SimpleRemoteFilesChanged', {changes: [{path: child_config, type: 'created'}],
  workspace: copy(g:simpleremote_workspace)})
assert_equal([child_config], g:remote_editorconfig_reads[reads_before :],
  'a direct negative-cache refresh does not fetch above a known root')
assert_equal(12, &l:shiftwidth)
remove(g:remote_editorconfigs, child_config)
g:remote_editorconfigs['/workspace/src/.editorconfig'] = join([
  '[*.py]', 'indent_style = space', 'indent_size = 3',
], "\n")

# A transport failure above the first `root = true` is a failure to read a
# file the walk was going to throw away: the part that decides this buffer is
# complete, so it applies.  The old sequential walk stopped at the root marker
# and never asked that directory at all.
simpleeditorconfig#ForgetRemote()
g:remote_editorconfigs['/workspace/src/.editorconfig'] = join([
  'root = true', '[*.py]', 'indent_style = space', 'indent_size = 5',
], "\n")
g:remote_fail = {'/workspace/.editorconfig': 'connection closed'}
RemoteBuffer('/workspace/src/lib/rooted_broken.py')
setlocal shiftwidth=7 noexpandtab
FireBufferRead(bufnr())
assert_equal(['/workspace/src/.editorconfig'],
  get(b:, 'simpleeditorconfig_sources', []),
  'a failure above the root cut must not discard the walk')
assert_equal(5, &l:shiftwidth)
assert_true(&l:expandtab)
# A proven cached root means the next buffer in the same directory no
# longer asks for the failed directory above the root.
g:remote_fail = {}
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/reasked.py')
FireBufferRead(bufnr())
assert_equal(reads_before, len(g:remote_editorconfig_reads),
  'a cached root cuts out even a previously failed ancestor')
assert_equal(5, &l:shiftwidth)
g:remote_editorconfigs['/workspace/src/.editorconfig'] = join([
  '[*.py]', 'indent_style = space', 'indent_size = 3',
], "\n")

# A transport failure inside the range the cut keeps is not "no
# .editorconfig": a walk that did not see the whole picture applies nothing
# rather than a partial, incoherent set.
simpleeditorconfig#ForgetRemote()
g:remote_fail = {'/workspace/.editorconfig': 'connection closed'}
RemoteBuffer('/workspace/src/lib/broken.py')
setlocal shiftwidth=7 noexpandtab
FireBufferRead(bufnr())
assert_equal(7, &l:shiftwidth, 'a failed walk must leave the buffer alone')
assert_false(&l:expandtab)
assert_equal([], get(b:, 'simpleeditorconfig_sources', []))
g:remote_fail = {}
# ... and a read that cannot even be issued (no workspace ready) does the same.
g:remote_refuse = true
RemoteBuffer('/workspace/src/lib/refused.py')
setlocal shiftwidth=7 noexpandtab
FireBufferRead(bufnr())
assert_equal(7, &l:shiftwidth)
assert_equal([], get(b:, 'simpleeditorconfig_sources', []))
g:remote_refuse = false
# A failure did not poison the cache: the next buffer walks and applies.
RemoteBuffer('/workspace/src/lib/after.py')
FireBufferRead(bufnr())
assert_equal(3, &l:shiftwidth)
assert_equal([
  '/workspace/.editorconfig', '/workspace/src/.editorconfig',
], b:simpleeditorconfig_sources)

# Asynchronous answers: the options land once every directory has replied,
# and a re-read that starts while a walk is in flight supersedes it — the
# earlier answers must not overwrite the later ones.
simpleeditorconfig#ForgetRemote()
g:remote_async = true
var abuf = RemoteBuffer('/workspace/src/lib/async.py')
setlocal shiftwidth=7
FireBufferRead(abuf)
assert_equal(7, &l:shiftwidth, 'nothing applies before the answers arrive')
assert_true(WaitFor(() => getbufvar(abuf, '&shiftwidth') == 3))
assert_equal([
  '/workspace/.editorconfig', '/workspace/src/.editorconfig',
], b:simpleeditorconfig_sources)
simpleeditorconfig#ForgetRemote()
var sbuf = RemoteBuffer('/workspace/src/lib/super.py')
setlocal shiftwidth=7
FireBufferRead(sbuf)
# The first walk captured indent_size = 3. An explicit invalidation
# distinguishes the newer data from otherwise coalescible requests.
g:remote_editorconfigs['/workspace/src/.editorconfig'] = join([
  '[*.py]', 'indent_style = space', 'indent_size = 4',
], "\n")
simpleeditorconfig#ForgetRemote()
FireBufferRead(sbuf)
assert_true(WaitFor(() => getbufvar(sbuf, '&shiftwidth') != 7))
sleep 50m
assert_equal(4, getbufvar(sbuf, '&shiftwidth'),
  'a superseded walk must not apply its answers')

# Supersession is not only remote-vs-remote.  A buffer can be repurposed while
# reads are in flight (or the integration can be disabled); any later local
# Apply() must invalidate the remote token before setting its own properties.
simpleeditorconfig#ForgetRemote()
var rolebuf = RemoteBuffer('/workspace/src/lib/role_change.py')
setlocal shiftwidth=7
FireBufferRead(rolebuf)
var remote_token = getbufvar(rolebuf, 'simpleeditorconfig_token', -1)
setlocal buftype=
unlet b:vimrc_remote
execute 'silent file ' .. fnameescape(BASE .. '/role_change.py')
simpleeditorconfig#Apply(rolebuf)
var local_token = getbufvar(rolebuf, 'simpleeditorconfig_token', -1)
assert_notequal(remote_token, local_token,
  'a local Apply() did not supersede the remote request token')
assert_equal(2, getbufvar(rolebuf, '&shiftwidth'))
sleep 50m
assert_equal(2, getbufvar(rolebuf, '&shiftwidth'),
  'late remote answers overwrote a later local Apply() on the same buffer')

var before_resource = getbufvar(rolebuf, 'simpleeditorconfig_token', -1)
execute 'source ' .. fnameescape(ROOT .. '/autoload/simpleeditorconfig.vim')
simpleeditorconfig#Apply(rolebuf)
assert_true(getbufvar(rolebuf, 'simpleeditorconfig_token', -1) > before_resource,
  're-sourcing the autoload script reused a live buffer token')

g:simpleeditorconfig_remote = []
var malformed_flag_buf = RemoteBuffer('/workspace/src/lib/malformed_flag.py')
setlocal shiftwidth=7
try
  FireBufferRead(malformed_flag_buf)
catch
  assert_report('a mistyped remote flag threw: ' .. v:exception)
endtry
assert_true(WaitFor(() => getbufvar(malformed_flag_buf, '&shiftwidth') == 4),
  'a mistyped remote flag did not fall back to enabled')
g:simpleeditorconfig_remote = 1

# Hold exact transport callbacks to prove both arrival orders, without timer
# guesses. Only the changed config re-reads; warm/negative/other in-flight
# paths and foreign workspace events are not invalidated.
set hidden
g:remote_editorconfigs['/workspace/src/.editorconfig'] = join([
  '[*.py]', 'indent_style = space', 'indent_size = 3',
], "\n")
simpleeditorconfig#ForgetRemote()
g:remote_async = false
var untouched = RemoteBuffer('/workspace/docs/untouched.py')
FireBufferRead(untouched)
setlocal shiftwidth=11
var unrelated_token = getbufvar(untouched, 'simpleeditorconfig_token')
g:remote_hold = true
g:remote_callbacks = []
reads_before = len(g:remote_editorconfig_reads)
var rbuf = RemoteBuffer('/workspace/src/lib/race.py')
setlocal shiftwidth=7
FireBufferRead(rbuf)
var shared = RemoteBuffer('/workspace/src/lib/also_open.py')
setlocal shiftwidth=9
FireBufferRead(shared)
var independent = RemoteBuffer('/workspace/notes/pending.py')
setlocal shiftwidth=10
FireBufferRead(independent)
assert_equal([
  '/workspace/src/lib/.editorconfig', '/workspace/src/.editorconfig',
  '/workspace/notes/.editorconfig',
], g:remote_editorconfig_reads[reads_before :], 'overlapping walks share pending files')
var foreign = extend(copy(g:simpleremote_workspace), {id: 77})
var target_path = '/workspace/src/.editorconfig'
var change = [{path: target_path, type: 'changed'}]
reads_before = len(g:remote_editorconfig_reads)
Fire('SimpleRemoteFilesChanged', {changes: change, workspace: foreign})
assert_equal(reads_before, len(g:remote_editorconfig_reads), 'foreign notification must not read')
# Same path, three distinct generations; the oldest is delivered before the
# newest, the middle one after. Only the shared current request may publish.
g:remote_editorconfigs[target_path] = "[*.py]\nindent_style = space\nindent_size = 4"
Fire('SimpleRemoteFilesChanged', {changes: change, workspace: copy(g:simpleremote_workspace)})
g:remote_editorconfigs[target_path] = "[*.py]\nindent_style = space\nindent_size = 6"
Fire('SimpleRemoteFilesChanged', {changes: change, workspace: copy(g:simpleremote_workspace)})
assert_equal([target_path, target_path], g:remote_editorconfig_reads[reads_before :])
assert_equal(5, len(g:remote_callbacks))
# Child + stale original + unaffected path finish before fresh config.
for idx in [0, 1, 2]
  var item = g:remote_callbacks[idx]
  call(item.callback, [item.ok, item.body])
endfor
assert_equal(7, getbufvar(rbuf, '&shiftwidth'), 'stale reply did not publish to original buffer')
assert_equal(9, getbufvar(shared, '&shiftwidth'), 'stale reply did not publish to shared buffer')
assert_true(index(getbufvar(independent, 'simpleeditorconfig_sources', []),
  '/workspace/.editorconfig') >= 0, 'unrelated in-flight negative miss must complete')
for idx in [4, 3]
  var item = g:remote_callbacks[idx]
  call(item.callback, [item.ok, item.body])
endfor
assert_equal(6, getbufvar(rbuf, '&shiftwidth'))
assert_equal(6, getbufvar(shared, '&shiftwidth'))
assert_equal(11, getbufvar(untouched, '&shiftwidth'), 'unrelated buffer must not re-apply')
assert_equal(unrelated_token, getbufvar(untouched, 'simpleeditorconfig_token'))
g:remote_hold = false
reads_before = len(g:remote_editorconfig_reads)
RemoteBuffer('/workspace/src/lib/after_race.py')
FireBufferRead(bufnr())
assert_equal(reads_before, len(g:remote_editorconfig_reads), 'new buffer reuses the fresh generation')
assert_equal(6, &l:shiftwidth)
set nohidden
g:remote_editorconfigs[target_path] = "[*.py]\nindent_style = space\nindent_size = 3"
simpleeditorconfig#ForgetRemote()

# Full workspace transitions also retire pending replies, without applying
# old contents to an open buffer or re-reading it in a different connection.
g:remote_async = true
reads_before = len(g:remote_editorconfig_reads)
var wbuf = RemoteBuffer('/workspace/src/lib/swapped.py')
setlocal shiftwidth=7
FireBufferRead(wbuf)
assert_equal(3, len(g:remote_editorconfig_reads) - reads_before)
var current_ws = g:simpleremote_workspace
g:simpleremote_workspace = extend(copy(current_ws), {id: 8})
Fire('SimpleRemoteWorkspaceChanged', {snapshot: copy(g:simpleremote_workspace)})
sleep 30m
assert_equal(7, getbufvar(wbuf, '&shiftwidth'), 'old workspace reply must not publish')
assert_match('remote cache: 0 file(s)',
  execute('call simpleeditorconfig#Health()'), 'old workspace reply must not re-fill cache')
reads_before = len(g:remote_editorconfig_reads)
FireBufferRead(wbuf)
assert_equal(reads_before, len(g:remote_editorconfig_reads),
  'old buffer generation must not read a same path in the new workspace')
g:simpleremote_workspace = current_ws
g:remote_async = false

# Info and Health name the workspace.
var info = execute('call simpleeditorconfig#Info()')
assert_match('workspace: ssh:devbox:workspace@12ms mode=virtual buffer=remote', info)
var health = execute('call simpleeditorconfig#Health()')
assert_match('remote reads: available', health)
assert_match('workspace: ssh:devbox:workspace@12ms mode=virtual', health)
assert_match('remote cache: \d\+ file(s)', health)

# ---------------------------------------------------------------------------
# An sshfs workspace is a mount SimpleRemote made of the remote root under
# ~/.local/state/vim/simpleremote/mounts, so the walk stops there: what sits
# above the mount point on this machine is not part of the project.
const MOUNT = tempname()
mkdir(MOUNT .. '/proj/src', 'p')
writefile([
  'root = true', '[*]', 'indent_style = space', 'indent_size = 9',
  'max_line_length = 120',
], MOUNT .. '/.editorconfig')
writefile([
  '[*]', 'indent_style = space', 'indent_size = 4',
], MOUNT .. '/proj/.editorconfig')
writefile(['x = 1'], MOUNT .. '/proj/src/a.py')
writefile(['y = 1'], MOUNT .. '/other.py')
const RESOLVED = resolve(MOUNT)
g:simpleremote_workspace = {id: 2, kind: 'ssh', target: 'devbox',
  root: '/srv/app', tree_root: '/srv/app', local_root: MOUNT .. '/proj/',
  mode: 'sshfs'}
execute 'edit ' .. fnameescape(MOUNT .. '/proj/src/a.py')
simpleeditorconfig#Apply(bufnr())
assert_equal([RESOLVED .. '/proj/.editorconfig'], b:simpleeditorconfig_sources,
  'a projected buffer must not read above the mount point')
assert_equal(4, &l:shiftwidth)
assert_equal(0, &l:textwidth)
info = execute('call simpleeditorconfig#Info()')
assert_match('mode=sshfs buffer=projected', info)
# A local file outside the projection walks as it always did.
execute 'edit ' .. fnameescape(MOUNT .. '/other.py')
simpleeditorconfig#Apply(bufnr())
assert_equal([RESOLVED .. '/.editorconfig'], b:simpleeditorconfig_sources)
assert_equal(9, &l:shiftwidth)
info = execute('call simpleeditorconfig#Info()')
assert_match('mode=sshfs buffer=local', info)
# local-map is a directory the user chose here; it inherits its surroundings.
g:simpleremote_workspace.mode = 'local-map'
execute 'edit ' .. fnameescape(MOUNT .. '/proj/src/a.py')
simpleeditorconfig#Apply(bufnr())
assert_equal([RESOLVED .. '/.editorconfig', RESOLVED .. '/proj/.editorconfig'],
  b:simpleeditorconfig_sources)
assert_equal(120, &l:textwidth)
# docker-bind is the host side of a bind mount — g:simpleremote_local_roots or
# the Source of the container's mount, either way a checkout the user keeps in
# their own tree.  Connecting a container must not change what an ordinary
# local buffer in it gets, so it inherits its surroundings like local-map.
g:simpleremote_workspace.mode = 'docker-bind'
simpleeditorconfig#Apply(bufnr())
assert_equal([RESOLVED .. '/.editorconfig', RESOLVED .. '/proj/.editorconfig'],
  b:simpleeditorconfig_sources,
  'a docker-bind checkout must keep inheriting from above the bind point')
assert_equal(120, &l:textwidth)
# It is still a projection, and Info() says so.
info = execute('call simpleeditorconfig#Info()')
assert_match('mode=docker-bind buffer=projected', info)
# Without a workspace the same buffer is an ordinary local file again.
unlet g:simpleremote_workspace
simpleeditorconfig#Apply(bufnr())
assert_equal(2, len(b:simpleeditorconfig_sources))
delete(MOUNT, 'rf')

# `unset` takes back a value an earlier section gave, and a .editorconfig is
# entitled to unset a key that nothing above it ever set.  Removing an absent
# key is E716, which used to be thrown out of Apply() on the BufReadPost path
# and cost the buffer every other property in the file, not only the unset one.
mkdir(BASE .. '/unset', 'p')
writefile([
  'root = true',
  '[*]',
  'indent_style = space',
  'indent_size = 4',
  '',
  '[*.md]',
  'indent_size = unset',
  'max_line_length = unset',
  'tab_width = 2',
], BASE .. '/unset/.editorconfig')
writefile(['# heading'], BASE .. '/unset/notes.md')
execute 'edit ' .. fnameescape(BASE .. '/unset/notes.md')
simpleeditorconfig#Apply(bufnr())
assert_false(has_key(b:simpleeditorconfig, 'indent_size'),
  'an unset key must be removed')
assert_false(has_key(b:simpleeditorconfig, 'max_line_length'),
  'unsetting a key nothing ever set must not abort the rest of the section')
assert_equal('2', b:simpleeditorconfig.tab_width)
assert_equal('space', b:simpleeditorconfig.indent_style)

# charset is not conditional on whitespace trimming.  The old BeforeWrite()
# returned before setting 'bomb' whenever trim_trailing_whitespace was absent,
# and a later reload without charset left its stale buffer flag behind.
mkdir(BASE .. '/bom', 'p')
writefile([
  'root = true', '[*.txt]', 'charset = utf-8-bom',
], BASE .. '/bom/.editorconfig')
writefile(['payload  '], BASE .. '/bom/data.txt')
execute 'edit ' .. fnameescape(BASE .. '/bom/data.txt')
simpleeditorconfig#Apply(bufnr())
assert_true(&l:bomb, 'utf-8-bom must apply without trim_trailing_whitespace')
simpleeditorconfig#BeforeWrite()
assert_equal('payload  ', getline(1), 'charset must not imply whitespace trimming')
writefile(['root = true', '[*.txt]', 'charset = utf-8'],
  BASE .. '/bom/.editorconfig')
simpleeditorconfig#Reload(bufnr())
assert_false(&l:bomb, 'utf-8 must remove a BOM requested by the old config')
assert_false(b:simpleeditorconfig_bomb, 'the compatibility flag must not stay stale')
writefile(['root = true', '[*.txt]'], BASE .. '/bom/.editorconfig')
simpleeditorconfig#Reload(bufnr())
assert_false(&l:bomb, 'removing charset must restore the original buffer baseline')

# Runtime enable/verbose flags accept only booleans/numbers.  A malformed value
# falls back instead of aborting BufReadPost/Reload halfway through applying a
# file's otherwise valid properties.
mkdir(BASE .. '/bad-options', 'p')
writefile(['root = true', '[*.txt]', 'indent_size = 2'],
  BASE .. '/bad-options/.editorconfig')
writefile(['payload'], BASE .. '/bad-options/data.txt')
execute 'edit! ' .. fnameescape(BASE .. '/bad-options/data.txt')
g:simpleeditorconfig_enable = []
g:simpleeditorconfig_verbose = 'loud'
try
  simpleeditorconfig#Reload(bufnr())
catch
  assert_report('mistyped runtime flags threw: ' .. v:exception)
endtry
assert_equal(2, &l:shiftwidth)
g:simpleeditorconfig_enable = 1
g:simpleeditorconfig_verbose = 0

# Explicit reload must bypass metadata caches: restores/sync tools may preserve
# an old timestamp while replacing a configuration with same-sized contents.
if has('unix') && executable('touch')
  var dir = BASE .. '/preserved-time'
  mkdir(dir, 'p')
  var config = dir .. '/.editorconfig'
  writefile(['root = true', '[*]', 'indent_size = 2'], config)
  system('touch -t 200001010000 ' .. shellescape(config))
  assert_equal(0, v:shell_error, 'could not set regression timestamp')
  var original_time = getftime(config)
  var original_size = getfsize(config)
  writefile(['payload'], dir .. '/data.txt')
  execute 'edit! ' .. fnameescape(dir .. '/data.txt')
  assert_equal(2, &l:shiftwidth)
  writefile(['root = true', '[*]', 'indent_size = 8'], config)
  system('touch -t 200001010000 ' .. shellescape(config))
  assert_equal(0, v:shell_error)
  assert_equal(original_time, getftime(config))
  assert_equal(original_size, getfsize(config))
  simpleeditorconfig#Apply()
  assert_equal(2, &l:shiftwidth, 'fixture did not exercise the local cache')
  SimpleEditorConfigReload
  assert_equal(8, &l:shiftwidth,
    'explicit reload reused stale metadata-matching local configuration')
endif

# A successful same-buffer reread updates the disk-derived EOF baseline.
var reread_dir = BASE .. '/reread'
mkdir(reread_dir, 'p')
writefile(['root = true', '[*]', 'indent_size = 3'], reread_dir .. '/.editorconfig')
var reread_file = reread_dir .. '/data.txt'
writefile(['payload'], reread_file)
execute 'edit! ' .. fnameescape(reread_file)
var reread_buf = bufnr()
assert_true(&l:endofline)
writefile(['payload'], reread_file, 'b')
edit!
assert_equal(reread_buf, bufnr())
assert_equal(3, &l:shiftwidth)
assert_false(&l:endofline, 'local reread restored the old final newline')
setlocal nofixendofline
write
assert_equal(0z7061796C6F6164, readblob(reread_file))
SimpleEditorConfigReload
assert_false(&l:endofline, 'config-only reload must retain the new disk baseline')

# Exercise the remote read event and delayed config reply with mock transport.
g:simpleremote_workspace = {id: 1, kind: 'ssh', target: 'devbox',
  root: '/workspace', tree_root: '/workspace', local_root: '', mode: 'virtual'}
g:remote_editorconfigs['/workspace/reread/.editorconfig'] =
  "root = true\n[*]\nindent_size = 3"
g:remote_fail = {}
g:remote_refuse = false
g:remote_hold = false
g:remote_async = true
simpleeditorconfig#ForgetRemote()
var remote_reread_buf = RemoteBuffer('/workspace/reread/data.txt', 'text')
setline(1, 'payload')
setlocal endofline nomodified
FireBufferRead(remote_reread_buf)
assert_true(WaitFor(() => get(get(b:, 'simpleeditorconfig', {}), 'indent_size', '') ==# '3'))
assert_true(&l:endofline)
simpleeditorconfig#ForgetRemote()
g:remote_editorconfigs['/workspace/reread/.editorconfig'] =
  "root = true\n[*]\nindent_size = 7"
setlocal noendofline nomodified
FireBufferRead(remote_reread_buf)
assert_true(WaitFor(() => get(get(b:, 'simpleeditorconfig', {}), 'indent_size', '') ==# '7'))
assert_equal(remote_reread_buf, bufnr())
assert_equal(7, &l:shiftwidth)
assert_false(&l:endofline, 'accepted remote config restored the old final newline')

assert_equal(2, exists(':SimpleEditorConfigReload'))
delete(BASE, 'rf')
if !empty(v:errors)
  writefile(v:errors, ROOT .. '/tests/errors.log')
  cquit
endif
qa!
