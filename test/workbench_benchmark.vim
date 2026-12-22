vim9script

# Run headless in the same isolated plugin HOME for each version.
# Time the menus without host rendering. Close only the measured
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

# A full file picker with no executable configured. Include a real edit
# before each cold sample and keep the same revision for the warm samples.
var project = tempname()
mkdir(project .. '/.git', 'p')
var file = project .. '/test_latency.py'
writefile(mapnew(range(1, 128), (_, n) => printf('def test_query_%d(): pass', n)), file)
execute 'silent edit ' .. fnameescape(file)
var cold: list<float> = []
var warm: list<float> = []
var metadata: list<float> = []
for i in range(36)
  setline(1, printf('def test_query_1(): pass  # %d', i))
  var started = reltime()
  var count = len(g:VimrcWorkbenchFileItems())
  if count != 128
    cquit 1
  endif
  var changed = reltimefloat(reltime(started)) * 1000.0
  started = reltime()
  g:VimrcWorkbenchFileItems()
  var cached = reltimefloat(reltime(started)) * 1000.0
  var opened = Measure('JVideFile', 'vimrc_file_items')
  if i > 0
    add(cold, changed)
    add(warm, cached)
    add(metadata, opened)
  endif
endfor
JVideFile
var file_query = FilterQuery('test 42')
g:VimrcCloseFileItems()
enew!
delete(project, 'rf')
sort(cold, 'f')
sort(warm, 'f')
sort(metadata, 'f')
sort(samples, 'f')
sort(quick, 'f')
sort(alternating, 'f')
writefile([json_encode({actions: offered, samples: len(samples), vimrc_ms: g:vimrc_load_ms,
  file_changed_ms: cold[17], file_cached_ms: warm[17], file_open_ms: metadata[17],
  file_open_p95_ms: metadata[33], file_filter_ms: file_query,
  filter_simple_ms: common, filter_fnr_ms: fuzzy,
  quick_median_ms: quick[17], quick_p95_ms: quick[33],
  median_ms: samples[17], p95_ms: samples[33],
  alternating_qf_median_ms: alternating[17], alternating_qf_p95_ms: alternating[33]})], '/dev/stdout')
qall!
