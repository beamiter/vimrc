vim9script

# Run headless in the same isolated plugin HOME for each version.
# Time both menus without host rendering. Close only the measured
# popup and never execute an action. Discard each first open.
set nomore
silent file workbench-sample.rs
setlocal filetype=rust

def Measure(command: string, marker: string): float
  var start = reltime()
  execute command
  var duration = reltimefloat(reltime(start)) * 1000.0
  var panels = filter(popup_list(), (_, id) => !!getwinvar(id, marker, false))
  if len(panels) != 1
    cquit 1
  endif
  popup_close(panels[0])
  return duration
enddef

var samples: list<float> = []
var quick: list<float> = []
var alternating: list<float> = []
var offered = len(g:VimrcWorkbenchCapabilities())
for i in range(36)
  var launch = Measure('VimrcGo', 'vimrc_go')
  var duration = Measure('VimrcActions', 'vimrc_actions')
  if i > 0
    add(samples, duration)
    add(quick, launch)
  endif
endfor
# Simulate results arriving and being cleared. Action availability changes
# with the list, while the keyboard mappings remain identical.
var item = {bufnr: bufnr(), lnum: 1, text: 'sample'}
for i in range(36)
  setqflist(i % 2 == 0 ? [] : [item], 'r')
  var duration = Measure('VimrcActions', 'vimrc_actions')
  if i > 0
    add(alternating, duration)
  endif
endfor
# Measure actual filter input and reset inside one live popup. Exclude
# opening time so it does not hide changes in the per-keystroke work.
def FilterQuery(query: string): float
  var timings: list<float> = []
  var keys = query .. "\<C-U>"
  for i in range(36)
    var start = reltime()
    feedkeys(keys, 'xt')
    if i > 0
      add(timings, reltimefloat(reltime(start)) * 1000.0)
    endif
  endfor
  return sort(timings, 'f')[17]
enddef

VimrcActions
var menu = filter(popup_list(), (_, id) => !!getwinvar(id, 'vimrc_actions', false))[0]
var original = getbufline(winbufnr(menu), 1, '$')
var common = FilterQuery('simple')
var fuzzy = FilterQuery('fnr')
if empty(original) || original !=# getbufline(winbufnr(menu), 1, '$')
  cquit 1
endif
popup_close(menu)
sort(samples, 'f')
sort(quick, 'f')
sort(alternating, 'f')
writefile([json_encode({actions: offered, samples: len(samples), vimrc_ms: g:vimrc_load_ms,
  filter_simple_ms: common, filter_fnr_ms: fuzzy,
  quick_median_ms: quick[17], quick_p95_ms: quick[33],
  median_ms: samples[17], p95_ms: samples[33],
  alternating_qf_median_ms: alternating[17], alternating_qf_p95_ms: alternating[33]})], '/dev/stdout')
qall!
