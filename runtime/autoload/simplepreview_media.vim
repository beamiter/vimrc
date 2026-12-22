vim9script
const Supervisor = expand('<sfile>:p:h:h') .. '/bin/supervise.py'
var player: job
var phase = 'idle'
var target = ''
var kind = ''
var code = -1
var generation = 0
var last_output = ''
var pending: dict<string> = {}

export def Status(): dict<any>
  return {state: phase, path: target, kind: kind, backend: 'external ffplay',
    exit_code: code, last_output: last_output, pending_path: get(pending, 'path', '')}
enddef

def Exited(id: number, _job: job, result: number)
  if id != generation
    return
  endif
  code = result
  phase = result == 0 ? 'exited' : 'failed'
  if !empty(pending)
    var request = pending
    pending = {}
    # Resolve again after supervisor cleanup. The queued file may have
    # disappeared or become a different kind while the previous player quit.
    try
      Preview(request.kind, request.path)
    catch
      phase = 'failed'
      target = request.path
      kind = request.kind
      code = -1
      last_output = strcharpart(strtrans(v:exception), 0, 512)
    endtry
  endif
enddef

def Output(id: number, _channel: channel, text: string)
  if id == generation
    var cleaned = trim(substitute(text, '[\r\n]', ' ', 'g'))
    if !empty(cleaned)
      last_output = strcharpart(strtrans(cleaned), 0, 512)
    endif
  endif
enddef

def StopCurrent()
  var owned = player
  if phase == 'running' && job_status(owned) == 'run'
    phase = 'stopping'
    ch_close_in(job_getchannel(owned))
  endif
enddef

export def Stop()
  pending = {}
  StopCurrent()
enddef

export def Preview(media_kind: string, path: string = '', replace: bool = false)
  if !replace && (phase == 'running' || phase == 'stopping')
    throw 'SimplePreview: stop the current media session first'
  endif
  if !has('unix') || !executable('python3') || !executable('ffplay')
    throw 'SimplePreview: media requires POSIX, Python 3 and ffplay; install dependencies yourself'
  endif
  var name = path
  if empty(name) && &l:filetype ==# 'simpletree' && exists('*simpletree#ExternalSelectedNode')
    var node = simpletree#ExternalSelectedNode()
    if empty(get(node, 'path', '')) || get(node, 'is_dir', true)
      throw 'SimplePreview: choose a media file in SimpleTree'
    endif
    name = node.path
  elseif empty(name)
    if &buftype != '' || empty(bufname()) || bufname() =~# '^\a[[:alnum:]+.-]*://'
      throw 'SimplePreview: choose a saved local media file'
    endif
    name = expand('%:p')
  endif
  if name =~# '[\r\n]' || name =~# '^\a[[:alnum:]+.-]*://'
    throw 'SimplePreview: only local media paths without newlines are accepted'
  endif
  name = resolve(fnamemodify(name, ':p'))
  if name =~# '[\r\n]'
    throw 'SimplePreview: only local media paths without newlines are accepted'
  endif
  if getftype(name) != 'file' || !filereadable(name)
    throw 'SimplePreview: media must be a readable regular file'
  endif
  var ext = tolower(fnamemodify(name, ':e'))
  var formats = ''
  var selected = ''
  if index(['png', 'jpg', 'jpeg', 'webp', 'bmp'], ext) >= 0
    selected = 'image'
    formats = 'png_pipe,jpeg_pipe,webp_pipe,bmp_pipe'
  elseif index(['mp4', 'm4v', 'mov', 'mkv', 'webm', 'avi'], ext) >= 0
    selected = 'video'
    formats = 'mov,matroska,webm,avi'
  endif
  if empty(selected) || (media_kind !=# 'auto' && media_kind !=# selected)
    throw 'SimplePreview: unsupported media extension (playlists and SVG are not supported)'
  endif
  if phase == 'running' || phase == 'stopping'
    # Only an explicit bang reaches this branch. Resolve the tree selection
    # now so later cursor movement cannot change the requested file.
    pending = {path: name, kind: selected}
    StopCurrent()
    return
  endif
  # No shell, URL handler, player configuration, playlist or network protocol.
  # Demuxer allowlist also rejects a playlist renamed to a permitted extension.
  var argv = ['ffplay', '-hide_banner', '-loglevel', 'error',
    '-protocol_whitelist', 'file', '-format_whitelist', formats,
    '-window_title', 'SimplePreview ' .. selected]
  if selected == 'video'
    add(argv, '-autoexit')
  endif
  # Absolute filename is an argv value, never parsed as an option or expression.
  argv += ['-i', name]
  target = name
  kind = selected
  code = -1
  last_output = ''
  generation += 1
  phase = 'running'
  player = job_start(['python3', Supervisor] + argv, {
    in_io: 'pipe', out_mode: 'raw', err_io: 'out', out_cb: function(Output, [generation]), stoponexit: 'term',
    exit_cb: function(Exited, [generation]),
  })
  if job_status(player) == 'fail'
    phase = 'failed'
    throw 'SimplePreview: media supervisor failed to start'
  endif
enddef
