vim9script

set nomore

# A new HOME must be usable with just this checkout, even before cargo runs.
const ROOT = g:jvide_root
const RUNTIME = ROOT .. '/runtime'
assert_equal(ROOT, g:vimrc_root)
assert_equal(1, g:vimrc_plugins_ready)
assert_equal(0, g:simpleplug_auto_install)
assert_equal(g:vimrc_context.plugin_home, g:simpleplug_dir)
assert_false(isdirectory(g:simpleplug_dir))
assert_equal(2, exists(':SimpleFinderFiles'))
assert_equal(2, exists(':SimpleCCHealth'))
assert_equal(2, exists(':SimplePairsToggle'))
assert_equal(2, exists(':PlugStatus'))
assert_equal('spacemacs', g:colors_name)
assert_equal(21, len(g:VimrcPluginHealth()))
assert_match('build idle', execute('JVideBuildStatus'))
execute 'edit ' .. fnameescape(ROOT .. '/.vimrc')
doautocmd VimEnter
JVideReload
VimrcReload
assert_equal(1, count(split(&runtimepath, '\\\@<!,'), escape(RUNTIME, ',*?[{$')))
assert_equal([], filter(split(&runtimepath, ','), (_, path) => path =~# '/plugged/simple'))
assert_equal(1, count(execute('autocmd jvide_build VimLeavePre'), 'JVideStopBuild'))
assert_match('build idle', execute('VimrcBootstrapStatus'))
assert_false(isdirectory(g:simpleplug_dir))

# Use the real five-host defaults, including their registered activity
# providers. Compact layouts used to omit all activity after a vertical split.
def CompactStatusAt(width: number): string
  &columns = width
  return simpleline#ActiveStatusline()
enddef

def g:VimrcCompactStatusProbe(): string
  return g:vimrc_compact_status_probe
enddef

var saved_term_program = $TERM_PROGRAM
var saved_columns = &columns
var saved_laststatus = &laststatus
var saved_sections = g:simpleline_sections
var saved_compact_exists = exists('g:simpleline_sections_compact')
var saved_compact = deepcopy(get(g:, 'simpleline_sections_compact', {}))
var saved_custom_right = deepcopy(get(g:, 'simpleline_custom_right', []))
var saved_buf = bufnr()
var saved_search = @/
var saved_hlsearch = v:hlsearch
try
  for host in ['anvil', 'forge', 'ember', 'frost', 'aether']
    $TERM_PROGRAM = host
    # Emulate a first load before SimpleLine supplies its empty layout dicts.
    unlet! g:simpleline_sections g:simpleline_sections_compact
    JVideReload
    assert_equal(['compact_status', 'position'], g:simpleline_sections_compact.right, host)
  endfor
  g:simpleline_sections = saved_sections
  enew
  setline(1, 'needle needle')
  cursor(1, 1)
  @/ = 'needle'
  v:hlsearch = 1
  # A global statusline makes each width independent of the current split.
  set laststatus=3
  g:simpleline_custom_right = [{fn: 'g:VimrcCompactStatusProbe', hl: 'SimpleLineDiagWarn'}]
  g:vimrc_compact_status_probe = 'Debug paused · Space dv'
  assert_match('Debug paused', CompactStatusAt(60))
  assert_notmatch('Space dv', CompactStatusAt(60))
  assert_notmatch('Debug paused', CompactStatusAt(40))
  assert_match('1/2', CompactStatusAt(80))
  assert_notmatch('1/2', CompactStatusAt(60))
  g:vimrc_compact_status_probe = 'Task ' .. repeat('long-task-name-', 20)
  var compact_task = CompactStatusAt(60)
  assert_match('Task long-task', compact_task)
  assert_notmatch(repeat('long-task-name-', 4), compact_task)
  g:vimrc_compact_status_probe = 'Task 100% %{1+1}'
  assert_match('100%% %%{1+1}', CompactStatusAt(80))
  g:simpleline_custom_right = [{fn: 'g:VimrcLargeFileStatusline', hl: 'SimpleLineDiagWarn'}]
  b:vimrc_large_file = 1
  b:vimrc_file_size = 2 * 1024 * 1024
  assert_match('BIG 2.0 MiB', CompactStatusAt(60))
  # Explicit compact layouts and provider opt-outs keep their own behavior.
  g:simpleline_custom_right = [{fn: 'g:VimrcCompactStatusProbe', compact: false}]
  assert_notmatch('100%%', CompactStatusAt(80))
  g:simpleline_sections_compact = {left: ['filename'], right: ['custom_right', 'position']}
  g:simpleline_custom_right = [{fn: 'g:VimrcCompactStatusProbe'}]
  g:vimrc_compact_status_probe = 'Debug paused · Space dv'
  assert_match('Debug paused · Space dv', CompactStatusAt(40))
  JVideReload
  assert_equal(['custom_right', 'position'], g:simpleline_sections_compact.right)
finally
  setlocal nomodified
  execute 'buffer ' .. saved_buf
  g:simpleline_custom_right = saved_custom_right
  g:simpleline_sections = saved_sections
  if saved_compact_exists
    g:simpleline_sections_compact = saved_compact
  else
    unlet! g:simpleline_sections_compact
  endif
  $TERM_PROGRAM = saved_term_program
  &columns = saved_columns
  &laststatus = saved_laststatus
  @/ = saved_search
  v:hlsearch = saved_hlsearch
  unlet! g:vimrc_compact_status_probe
endtry

# Exercise background jobs with a tiny private stand-in, never the real build.
const TEST_ROOT = tempname() .. ' JVide build'
const SCRIPT = TEST_ROOT .. '/utils/build.sh'
mkdir(TEST_ROOT .. '/utils', 'p')
g:jvide_test_builds = 0
autocmd User JVideBuildComplete g:jvide_test_builds += 1

def WaitForBuild()
  var start = reltime()
  while g:JVideBuilding() && reltimefloat(reltime(start)) < 4.0
    sleep 10m
  endwhile
  assert_false(g:JVideBuilding(), 'build timed out')
enddef

try
  g:vimrc_context.root = TEST_ROOT
  writefile(['echo "fixture failure" >&2', 'exit 7'], SCRIPT)
  JVideBuild
  WaitForBuild()
  sleep 20m
  assert_match('build failed', execute('JVideBuildStatus'))
  assert_match('fixture failure', execute('JVideBuildStatus'))
  assert_equal(0, g:jvide_test_builds)

  writefile(['exec sleep 30'], SCRIPT)
  JVideBuild
  JVideReload
  assert_true(g:JVideBuilding())
  assert_match('正在更新或构建', execute('JVideBuild'))
  JVideBuildStop
  WaitForBuild()
  assert_match('build stopped', execute('JVideBuildStatus'))
  assert_equal(0, g:jvide_test_builds)

  g:vimrc_context.root = TEST_ROOT
  writefile(['echo "fixture success"'], SCRIPT)
  VimrcBootstrapRetry
  WaitForBuild()
  assert_match('build ready', execute('JVideBuildStatus'))
  assert_notmatch('fixture failure', execute('JVideBuildStatus'))
  assert_equal(1, g:jvide_test_builds)
finally
  g:vimrc_context.root = ROOT
  delete(TEST_ROOT, 'rf')
endtry

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
