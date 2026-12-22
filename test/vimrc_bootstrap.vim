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
