vim9script

# Run headless in the same isolated plugin HOME for each version.
# Each row is one warm action-menu open in milliseconds. No UI rendering
# time is included. Leave other popups alone and never execute a result.
set nomore
silent file workbench-sample.rs
setlocal filetype=rust
var samples: list<float> = []
var offered = 0
for i in range(36)
  offered = len(g:VimrcWorkbenchCapabilities())
  var start = reltime()
  VimrcActions
  var duration = reltimefloat(reltime(start)) * 1000.0
  var panels = filter(popup_list(), (_, id) => !!getwinvar(id, 'vimrc_actions', false))
  if len(panels) != 1
    cquit 1
  endif
  popup_close(panels[0])
  if i > 0
    add(samples, duration)
  endif
endfor
sort(samples, 'f')
writefile([json_encode({actions: offered, samples: len(samples), vimrc_ms: g:vimrc_load_ms,
  median_ms: samples[17], p95_ms: samples[33]})], '/dev/stdout')
qall!
