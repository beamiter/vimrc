vim9script

# Lazy loading beyond `for` and `on`: autocommand events, mode-aware key
# triggers, and declared dependencies.
#
# Nothing here starts the daemon.  Every fixture is a local directory declared
# with {dir: ...}, so what is under test is only the registry, the trigger
# machinery and 'runtimepath'.
#
# This script runs before VimEnter, so v:vim_did_enter is 0 and End() does not
# source an eager plugin itself — Vim's own startup scan would.  Where a test
# is about eager loading it therefore asserts on 'runtimepath', which is the
# thing that scan reads, and in the order it reads it.

set nomore
g:simpleplug_auto_install = 0

var root = fnamemodify(expand('<sfile>'), ':p:h:h')
execute 'set runtimepath^=' .. fnameescape(root)
execute 'source ' .. fnameescape(root .. '/plugin/simpleplug.vim')

var plugdir = '/tmp/simpleplug-vim-lazy'
var event_fixture = root .. '/tests/fixtures/event-plugin'
var mode_fixture = root .. '/tests/fixtures/mode-plugin'
var dep_core = root .. '/tests/fixtures/dep-core'
var dep_user = root .. '/tests/fixtures/dep-user'

def Rtp(): list<string>
  return split(&runtimepath, ',')
enddef

# ---------------------------------------------------------------------------
# event: the plugin waits for an autocommand event, then sees it happen
# ---------------------------------------------------------------------------

simpleplug#Begin(plugdir)
simpleplug#Plug('local/event-plugin', {
  as: 'event-fixture',
  dir: event_fixture,
  event: 'InsertEnter',
})
simpleplug#End()

assert_false(exists('g:simpleplug_event_fixture_loaded'), 'event plugin loaded eagerly')
assert_true(index(Rtp(), event_fixture) < 0, 'event plugin left on runtimepath')

doautocmd InsertEnter
assert_equal(1, get(g:, 'simpleplug_event_fixture_loaded', 0),
  'InsertEnter did not load the plugin declared for it')
assert_true(index(Rtp(), event_fixture) >= 0, 'event plugin missing from runtimepath after load')
# The re-fire is the whole point: the plugin's own InsertEnter handler was
# registered *during* this InsertEnter, so without it the event that woke the
# plugin is the one event the plugin never handles.
assert_equal(1, get(g:, 'simpleplug_event_fixture_insert', 0),
  'the event that woke the plugin was not re-fired at it')

# The trigger is spent: a second InsertEnter must not re-source the plugin.
doautocmd InsertEnter
assert_equal(1, get(g:, 'simpleplug_event_fixture_loaded', 0),
  'the event trigger fired twice')
assert_equal(2, get(g:, 'simpleplug_event_fixture_insert', 0),
  'the loaded plugin stopped seeing the event it was deferred to')

# g:simpleplug_lazy_event_refire = 0 keeps the deferral without the second
# delivery, for an event whose handlers must not run twice.
unlet g:simpleplug_event_fixture_loaded
unlet g:simpleplug_event_fixture_insert
autocmd! SimplePlugEventFixture
g:simpleplug_lazy_event_refire = 0
simpleplug#Begin(plugdir)
simpleplug#Plug('local/event-plugin', {
  as: 'event-fixture-norefire',
  dir: event_fixture,
  event: 'InsertEnter',
})
simpleplug#End()
doautocmd InsertEnter
assert_equal(1, get(g:, 'simpleplug_event_fixture_loaded', 0),
  'the plugin did not load with re-firing switched off')
assert_false(exists('g:simpleplug_event_fixture_insert'),
  'the event was re-fired although g:simpleplug_lazy_event_refire is 0')
g:simpleplug_lazy_event_refire = 1

# "Set it to 0" is also written `v:false`, and Vim9 refuses to compare a bool
# with a number: read with `== 0`, the option turned the user's first InsertEnter
# into E1138 thrown out of our own autocommand.  Every boolean-ish option here
# has to be read the tolerant way.
unlet g:simpleplug_event_fixture_loaded
autocmd! SimplePlugEventFixture
g:simpleplug_lazy_event_refire = v:false
simpleplug#Begin(plugdir)
simpleplug#Plug('local/event-plugin', {
  as: 'event-fixture-boolfalse',
  dir: event_fixture,
  event: 'InsertEnter',
})
simpleplug#End()
var bool_error = ''
try
  doautocmd InsertEnter
catch
  bool_error = v:exception
endtry
assert_equal('', bool_error,
  'g:simpleplug_lazy_event_refire = v:false threw out of the autocommand')
assert_equal(1, get(g:, 'simpleplug_event_fixture_loaded', 0),
  'v:false kept the plugin from loading at all')
assert_false(exists('g:simpleplug_event_fixture_insert'),
  'v:false did not switch the re-fire off')
g:simpleplug_lazy_event_refire = 1

# The same hazard, in the one place a second exception is least welcome:
# g:simpleplug_debug = v:true is ordinary, and Log() is called almost only from
# `catch` blocks.  The broken fixture throws while being sourced, which is
# exactly such a block — the failure must stay swallowed and reported.
g:simpleplug_debug = v:true
simpleplug#Begin(plugdir)
simpleplug#Plug('local/broken-plugin', {
  as: 'broken-fixture',
  dir: root .. '/tests/fixtures/broken-plugin',
  event: 'InsertEnter',
})
simpleplug#End()
var debug_error = ''
var debug_log = ''
try
  debug_log = execute('doautocmd InsertEnter')
catch
  debug_error = v:exception
endtry
g:simpleplug_debug = 0
assert_equal('', debug_error,
  'g:simpleplug_debug = v:true threw while reporting a source failure')
assert_equal(1, get(g:, 'simpleplug_broken_fixture_sourced', 0),
  'the broken fixture was never sourced, so nothing reached the log')
assert_match('source error', debug_log,
  'the debug log did not report the source failure: ' .. string(debug_log))

# The other direction is the one the guard exists for.  Log() is called from
# every catch block in this plugin, so with g:simpleplug_debug unset — which is
# every user who never asked for it — a transient source or git failure has to
# reach nobody.  Same broken fixture, same reporting path, no output.
unlet g:simpleplug_debug
simpleplug#Begin(plugdir)
simpleplug#Plug('local/broken-plugin', {
  as: 'broken-fixture-quiet',
  dir: root .. '/tests/fixtures/broken-plugin',
  event: 'InsertEnter',
})
simpleplug#End()
var quiet_log = execute('doautocmd InsertEnter')
g:simpleplug_debug = 0
assert_equal(2, get(g:, 'simpleplug_broken_fixture_sourced', 0),
  'the quiet run never reached the reporting path, so it proves nothing')
assert_notmatch('SimplePlug', quiet_log,
  'Log() spoke although g:simpleplug_debug is unset: ' .. string(quiet_log))

# An event may carry a pattern, and only a matching buffer may wake the plugin.
unlet g:simpleplug_event_fixture_loaded
autocmd! SimplePlugEventFixture
simpleplug#Begin(plugdir)
simpleplug#Plug('local/event-plugin', {
  as: 'event-fixture-pattern',
  dir: event_fixture,
  event: 'BufReadPre *.evtfixture',
})
simpleplug#End()
edit /tmp/simpleplug-vim-lazy-nomatch.txt
doautocmd BufReadPre
assert_false(exists('g:simpleplug_event_fixture_loaded'),
  'a buffer outside the declared pattern woke the plugin')
edit /tmp/simpleplug-vim-lazy-match.evtfixture
doautocmd BufReadPre
assert_equal(1, get(g:, 'simpleplug_event_fixture_loaded', 0),
  'a matching buffer did not wake the plugin')

# Several patterns may follow the event name.  :autocmd ends its pattern at the
# first blank, so they have to reach it joined with ',' — joined with a blank
# the first word would be the only pattern and every other word would be read
# as the command to run, swallowing ++once and erroring on every match.
for tail in ['evtone', 'evttwo']
  unlet! g:simpleplug_event_fixture_loaded
  autocmd! SimplePlugEventFixture
  simpleplug#Begin(plugdir)
  simpleplug#Plug('local/event-plugin', {
    as: 'event-fixture-patterns-' .. tail,
    dir: event_fixture,
    event: 'BufReadPre *.evtone *.evttwo',
  })
  simpleplug#End()
  execute 'edit /tmp/simpleplug-vim-lazy-list.' .. tail
  v:errmsg = ''
  silent! doautocmd BufReadPre
  assert_equal(1, get(g:, 'simpleplug_event_fixture_loaded', 0),
    printf('a *.%s buffer did not wake the plugin declared for that pattern list', tail))
  assert_equal('', v:errmsg,
    printf('firing the event on a *.%s buffer raised an error', tail))
endfor

# The other side of that: a blank that is part of one pattern is written the
# way :autocmd itself writes it, '\ ', and must not be read as a separator.
unlet! g:simpleplug_event_fixture_loaded
autocmd! SimplePlugEventFixture
simpleplug#Begin(plugdir)
simpleplug#Plug('local/event-plugin', {
  as: 'event-fixture-escaped-blank',
  dir: event_fixture,
  event: 'BufReadPre /tmp/simpleplug-vim-lazy\ blank.evtblank',
})
simpleplug#End()
edit /tmp/simpleplug-vim-lazy\ blank.evtblank
v:errmsg = ''
silent! doautocmd BufReadPre
assert_equal(1, get(g:, 'simpleplug_event_fixture_loaded', 0),
  'a pattern whose blank was escaped did not wake the plugin')
assert_equal('', v:errmsg, 'a pattern whose blank was escaped raised an error')

# Not every event matches its pattern against a file name: FileType matches on
# the filetype, User on the user event name.  Such an event must reach the
# plugin that was deferred to it just like a buffer event does.
silent! unlet g:simpleplug_event_fixture_loaded
silent! unlet g:simpleplug_event_fixture_ft
autocmd! SimplePlugEventFixture
simpleplug#Begin(plugdir)
simpleplug#Plug('local/event-plugin', {
  as: 'event-fixture-filetype',
  dir: event_fixture,
  event: 'FileType evtfixture',
})
simpleplug#End()
doautocmd FileType evtfixture
assert_equal(1, get(g:, 'simpleplug_event_fixture_loaded', 0),
  'a FileType event did not load the plugin declared for it')
assert_equal(1, get(g:, 'simpleplug_event_fixture_ft', 0),
  'the FileType occurrence that woke the plugin never reached it')

# A misspelt event name would otherwise mean a plugin that never loads and
# never says why.  It is rejected at registration, leaving the plugin eager.
unlet g:simpleplug_event_fixture_loaded
autocmd! SimplePlugEventFixture
simpleplug#Begin(plugdir)
silent! simpleplug#Plug('local/event-plugin', {
  as: 'event-fixture-bogus',
  dir: event_fixture,
  event: 'NoSuchEventPlease',
})
simpleplug#End()
assert_true(index(Rtp(), event_fixture) >= 0,
  'a plugin with only an unknown event trigger was left deferred forever')

# ---------------------------------------------------------------------------
# on: {keys, modes} — a trigger that exists in insert or cmdline mode only
# ---------------------------------------------------------------------------

simpleplug#Begin(plugdir)
simpleplug#Plug('local/mode-plugin', {
  as: 'mode-fixture',
  dir: mode_fixture,
  on: [
    {keys: '<Plug>(ModeFixtureI)', modes: 'i'},
    {keys: '<Plug>(ModeFixtureC)', modes: 'c'},
  ],
})
simpleplug#End()

assert_false(exists('g:simpleplug_mode_fixture_loaded'), 'mode-lazy plugin loaded eagerly')
assert_match('simpleplug#LazyLoadMap', maparg('<Plug>(ModeFixtureI)', 'i'),
  'insert-mode stub was not installed')
assert_equal('', maparg('<Plug>(ModeFixtureI)', 'n'),
  'an insert-only trigger leaked into normal mode')
assert_match('simpleplug#LazyLoadMap', maparg('<Plug>(ModeFixtureC)', 'c'),
  'cmdline-mode stub was not installed')

feedkeys("i\<Plug>(ModeFixtureI)\<Esc>", 'x')
assert_equal(1, get(g:, 'simpleplug_mode_fixture_loaded', 0),
  'an insert-mode trigger did not load the plugin')
assert_equal(1, get(g:, 'simpleplug_mode_fixture_insert', 0),
  'the insert-mode key was not replayed into the real mapping')
assert_notmatch('simpleplug#LazyLoadMap', maparg('<Plug>(ModeFixtureI)', 'i'),
  'the insert-mode stub survived the load')
# The cmdline trigger of the same plugin is spent too, and unmapping it is only
# half the job: the stub must also be off the lazy-map list, because what sits
# under those keys now is the mapping the plugin itself installed, and Begin()
# unmaps everything that list still names.
simpleplug#Begin(plugdir)
assert_match('mode_fixture_cmdline', maparg('<Plug>(ModeFixtureC)', 'c'),
  'the cmdline-mode stub of an already-loaded plugin was left armed')

# The same for cmdline mode, from a clean registration.
iunmap <Plug>(ModeFixtureI)
cunmap <Plug>(ModeFixtureC)
unlet g:simpleplug_mode_fixture_loaded
simpleplug#Begin(plugdir)
simpleplug#Plug('local/mode-plugin', {
  as: 'mode-fixture-cmdline',
  dir: mode_fixture,
  on: [{keys: '<Plug>(ModeFixtureC)', modes: 'c'}],
})
simpleplug#End()
feedkeys(":\<Plug>(ModeFixtureC)\<CR>", 'x')
assert_equal(1, get(g:, 'simpleplug_mode_fixture_loaded', 0),
  'a cmdline-mode trigger did not load the plugin')
assert_equal(1, get(g:, 'simpleplug_mode_fixture_cmdline', 0),
  'the cmdline-mode key was not replayed into the real mapping')

# An unknown mode letter is refused rather than silently mapping nothing.
iunmap <Plug>(ModeFixtureI)
unlet g:simpleplug_mode_fixture_loaded
simpleplug#Begin(plugdir)
silent! simpleplug#Plug('local/mode-plugin', {
  as: 'mode-fixture-bogus',
  dir: mode_fixture,
  on: [{keys: '<Plug>(ModeFixtureI)', modes: 'z'}],
})
simpleplug#End()
assert_equal('', maparg('<Plug>(ModeFixtureI)', 'i'),
  'a trigger with an unknown mode was installed anyway')
assert_true(index(Rtp(), mode_fixture) >= 0,
  'a plugin whose only trigger was rejected was left deferred forever')

# ---------------------------------------------------------------------------
# dependencies
# ---------------------------------------------------------------------------

# A lazy plugin loads its lazy dependency first, and does it on the trigger,
# not at startup.
silent! delcommand DepCoreCommand
silent! delcommand DepUserCommand
g:simpleplug_dep_order = []
simpleplug#Begin(plugdir)
simpleplug#Plug('local/dep-user', {
  as: 'dep-user',
  dir: dep_user,
  on: 'DepUserCommand',
  dependencies: ['dep-core'],
})
simpleplug#Plug('local/dep-core', {
  as: 'dep-core',
  dir: dep_core,
  on: 'DepCoreCommand',
})
simpleplug#End()
assert_equal([], g:simpleplug_dep_order, 'a dependency was loaded at startup')
DepUserCommand
assert_equal(['core', 'user'], g:simpleplug_dep_order,
  'the dependency was not sourced before the plugin that declared it')
assert_true(index(Rtp(), dep_core) >= 0, 'the dependency is not on runtimepath')

# A missing registered dependency must not consume the dependant's stub.
silent! delcommand DepUserCommand
g:simpleplug_dep_order = []
var retry_dir = tempname()
mkdir(retry_dir, 'p')
simpleplug#Begin(plugdir)
simpleplug#Plug('local/dep-user', {as: 'retry-user', dir: dep_user,
  on: 'DepUserCommand', dependencies: ['local/retry-core']})
simpleplug#Plug('local/retry-core', {as: 'retry-core', dir: retry_dir, rtp: 'editor/vim'})
silent simpleplug#End()
silent DepUserCommand
assert_equal([], g:simpleplug_dep_order)
assert_equal(2, exists(':DepUserCommand'))
var problems = execute('PlugInspect!')
assert_match('retry-user.*unavailable dependency: retry-core', problems)
assert_match('retry-core  missing runtime', problems)
assert_match('Required by: retry-user', execute('PlugInspect retry-core'))
mkdir(retry_dir .. '/editor/vim/plugin', 'p')
writefile(['call add(g:simpleplug_dep_order, "core")'], retry_dir .. '/editor/vim/plugin/retry.vim')
assert_match('No runtime or dependency issues', execute('PlugInspect!'))
DepUserCommand
assert_equal(['core', 'user'], g:simpleplug_dep_order)
delete(retry_dir, 'rf')

# A dependency may be named by the repository string it was declared with.
silent! delcommand DepCoreCommand
silent! delcommand DepUserCommand
g:simpleplug_dep_order = []
simpleplug#Begin(plugdir)
simpleplug#Plug('local/dep-user', {
  as: 'dep-user-byrepo',
  dir: dep_user,
  on: 'DepUserCommand',
  dependencies: ['local/dep-core'],
})
simpleplug#Plug('local/dep-core', {as: 'dep-core-byrepo', dir: dep_core, on: 'DepCoreCommand'})
simpleplug#End()
DepUserCommand
assert_equal(['core', 'user'], g:simpleplug_dep_order,
  'a dependency named by its repository string was not resolved')

# An eager plugin's dependency cannot stay deferred: "first" is decided by
# 'runtimepath' order at startup, and a trigger that never fires never gets
# there.  The dependency is promoted to eager and placed ahead of it.
&runtimepath = join(filter(Rtp(), (_, e) =>
  e !=# dep_core && e !=# dep_user), ',')
simpleplug#Begin(plugdir)
simpleplug#Plug('local/dep-user', {
  as: 'dep-user-eager',
  dir: dep_user,
  dependencies: ['dep-core-lazy'],
})
simpleplug#Plug('local/dep-core', {as: 'dep-core-lazy', dir: dep_core, for: 'rust'})
simpleplug#End()
var rtp = Rtp()
assert_true(index(rtp, dep_core) >= 0,
  'a dependency of an eager plugin was left deferred')
assert_true(index(rtp, dep_core) < index(rtp, dep_user),
  'the dependency is not ahead of its dependant on runtimepath')

# Declaration order is preserved for everything a dependency edge does not
# move, so adding the feature does not reshuffle anyone else's runtimepath.
&runtimepath = join(filter(Rtp(), (_, e) =>
  e !=# dep_core && e !=# dep_user), ',')
simpleplug#Begin(plugdir)
simpleplug#Plug('local/dep-core', {as: 'dep-core-plain', dir: dep_core})
simpleplug#Plug('local/dep-user', {as: 'dep-user-plain', dir: dep_user})
simpleplug#End()
rtp = Rtp()
assert_true(index(rtp, dep_user) < index(rtp, dep_core),
  'runtimepath order changed for plugins that declare no dependencies')

# A cycle must be reported and fall back, not hang and not lose a plugin.
&runtimepath = join(filter(Rtp(), (_, e) =>
  e !=# dep_core && e !=# dep_user), ',')
simpleplug#Begin(plugdir)
simpleplug#Plug('local/dep-core', {as: 'cycle-a', dir: dep_core, dependencies: ['cycle-b']})
simpleplug#Plug('local/dep-user', {as: 'cycle-b', dir: dep_user, dependencies: ['cycle-a']})
silent simpleplug#End()
rtp = Rtp()
assert_true(index(rtp, dep_core) >= 0, 'a plugin in a dependency cycle was dropped')
assert_true(index(rtp, dep_user) >= 0, 'a plugin in a dependency cycle was dropped')

# A dependency on something that was never declared is reported, and the
# plugin that declared it still loads.
silent! delcommand DepUserCommand
g:simpleplug_dep_order = []
simpleplug#Begin(plugdir)
simpleplug#Plug('local/dep-user', {
  as: 'dep-user-missing',
  dir: dep_user,
  on: 'DepUserCommand',
  dependencies: ['not-declared-anywhere', 'https://private.example/repo.git'],
})
silent simpleplug#End()
var details = execute('PlugInspect! dep-user-missing')
assert_match('unregistered dependency: not-declared-anywhere', details)
assert_notmatch('private.example', details)
assert_notmatch('private.example', execute('messages'))
silent DepUserCommand
assert_equal(['user'], g:simpleplug_dep_order,
  'an unresolvable dependency stopped its dependant from loading')

# `for` has to load ftplugin/, not just plugin/. Users typically already ran
# `filetype plugin on` before simpleplug#End(), so filetypeplugin sits in
# front of SimplePlugLazy and misses the plugin on the waking FileType.
filetype plugin on
var for_ft_home = tempname()
mkdir(for_ft_home .. '/plugin', 'p')
mkdir(for_ft_home .. '/ftplugin', 'p')
writefile([
  'vim9script',
  'g:simpleplug_for_body = 1',
], for_ft_home .. '/plugin/body.vim')
writefile([
  'vim9script',
  'g:simpleplug_for_ftplugin = 1',
], for_ft_home .. '/ftplugin/simpleplugforft.vim')
simpleplug#Begin(plugdir)
simpleplug#Plug('local/for-ftplugin', {
  as: 'for-ftplugin',
  dir: for_ft_home,
  for: 'simpleplugforft',
})
simpleplug#End()
new
setfiletype simpleplugforft
assert_equal(1, get(g:, 'simpleplug_for_body', 0),
  'for plugin body did not load on FileType')
assert_equal(1, get(g:, 'simpleplug_for_ftplugin', 0),
  'for plugin ftplugin did not run on the waking FileType')
bwipeout!
delete(for_ft_home, 'rf')

# An event trigger spent on a missing runtime must still fire after the
# checkout appears. ++once would retire it on the failed attempt.
var event_retry = tempname()
mkdir(event_retry, 'p')
simpleplug#Begin(plugdir)
simpleplug#Plug('local/event-retry', {
  as: 'event-retry',
  dir: event_retry,
  event: 'User SimplePlugEventRetry',
})
simpleplug#End()
delete(event_retry, 'rf')
silent doautocmd User SimplePlugEventRetry
assert_false(exists('g:simpleplug_event_retry_loaded'),
  'missing event plugin was marked loaded')
mkdir(event_retry .. '/plugin', 'p')
writefile([
  'vim9script',
  'g:simpleplug_event_retry_loaded = 1',
], event_retry .. '/plugin/retry.vim')
silent doautocmd User SimplePlugEventRetry
assert_equal(1, get(g:, 'simpleplug_event_retry_loaded', 0),
  'the event trigger was spent on the failed load')
delete(event_retry, 'rf')

# A typo in `on` must not abort End() and drop every plugin declared after it.
var sibling_dir = tempname()
mkdir(sibling_dir .. '/plugin', 'p')
writefile(['vim9script', 'g:simpleplug_end_sibling = 1'],
  sibling_dir .. '/plugin/sib.vim')
var badlazy_dir = tempname()
mkdir(badlazy_dir .. '/plugin', 'p')
writefile(['vim9script'], badlazy_dir .. '/plugin/bad.vim')
simpleplug#Begin(plugdir)
simpleplug#Plug('local/end-sibling', {as: 'end-sibling', dir: sibling_dir})
simpleplug#Plug('local/end-badlazy', {as: 'end-badlazy', dir: badlazy_dir, on: 'fzf'})
silent simpleplug#End()
assert_true(index(Rtp(), sibling_dir) >= 0,
  'End() dropped a later plugin after a bad on: trigger')
delete(sibling_dir, 'rf')
delete(badlazy_dir, 'rf')

if !empty(v:errors)
  for error in v:errors
    echom error
  endfor
  cquit 1
endif
qa!
