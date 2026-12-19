vim9script

# Run headless in the same isolated plugin HOME for each version.
# Time both menus without host rendering. Close only the measured
# popup and never execute an action. Discard each first open.
set nomore
silent file workbench-sample.rs
setlocal filetype=rust
var samples: list<float> = []
var quick: list<float> = []
var offered = 0
for i in range(36)
  var start = reltime()
  VimrcGo
  var launch = reltimefloat(reltime(start)) * 1000.0
  var menus = filter(popup_list(), (_, id) => !!getwinvar(id, 'vimrc_go', false))
  if len(menus) != 1
    cquit 1
  endif
  popup_close(menus[0])
  offered = len(g:VimrcWorkbenchCapabilities())
  start = reltime()
  VimrcActions
  var duration = reltimefloat(reltime(start)) * 1000.0
  var panels = filter(popup_list(), (_, id) => !!getwinvar(id, 'vimrc_actions', false))
  if len(panels) != 1
    cquit 1
  endif
  popup_close(panels[0])
  if i > 0
    add(samples, duration)
    add(quick, launch)
  endif
endfor
sort(samples, 'f')
sort(quick, 'f')
writefile([json_encode({actions: offered, samples: len(samples), vimrc_ms: g:vimrc_load_ms,
  quick_median_ms: quick[17], quick_p95_ms: quick[33],
  median_ms: samples[17], p95_ms: samples[33]})], '/dev/stdout')
qall!
