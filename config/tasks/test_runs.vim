vim9script

import './test_discovery.vim' as Discovery
import './task_results.vim' as Results

# Runners are user-owned per-root argv lists, never executable strings read
# from a checkout. Prefer the language of the source in polyglot projects.
const EXTENSIONS = {
  pytest: ['py'], go: ['go'], cargo: ['rs'],
  jest: ['js', 'jsx', 'ts', 'tsx', 'mjs', 'cjs', 'mts', 'cts'],
  vitest: ['js', 'jsx', 'ts', 'tsx', 'mjs', 'cjs', 'mts', 'cts'],
}

# A session preset is explicitly selected by the user. Do not probe a
# checkout for commands or write a configuration file on its behalf.
const PRESETS = {
  pytest: ['python3', '-m', 'pytest', '-q'],
  go: ['go', 'test'], cargo: ['cargo', 'test'],
  jest: ['./node_modules/.bin/jest', '--runInBand'],
  vitest: ['./node_modules/.bin/vitest', 'run'],
}
var sessions: dict<string> = {}

export def Active(): bool
  return exists('g:vimrc_tests') || !empty(sessions)
enddef

export def Complete(prefix: string, _: string, _: number): list<string>
  return filter(sort(keys(PRESETS)) + ['off'], (_, key) => stridx(key, prefix) == 0)
enddef

export def Choices(): list<dict<any>>
  var result: list<dict<any>> = []
  var ext = expand('%:e')
  for [i, name] in items(sort(keys(PRESETS)))
    add(result, {name: name, matches: index(EXTENSIONS[name], ext) >= 0,
      display: printf(' %d.  %-8s  %s', i + 1, name, join(PRESETS[name]))})
  endfor
  add(result, {name: 'off', matches: false,
    display: printf(' %d.  关闭临时设置', len(result) + 1)})
  return result
enddef

export def Setup(root: string, choice: string): bool
  if empty(root) || !g:VimrcLocalProjectSource()
    g:VimrcWarn('请在可信的本地项目文件中选择测试运行器')
    return false
  endif
  var runner = choice
  if empty(runner)
    var choices = Choices()
    var selected = inputlist(['只对可信项目启用，本会话有效，0 取消', root]
      + mapnew(choices, (_, item) => item.display))
    if selected < 1 || selected > len(choices) || !g:VimrcLocalProjectSource()
        || g:VimrcProjectRoot('', true) !=# root
      return false
    endif
    runner = choices[selected - 1].name
  endif
  if runner ==# 'off'
    if has_key(sessions, root)
      remove(sessions, root)
    endif
    g:VimrcInfo('已关闭本项目的临时测试设置')
    return true
  endif
  var all: any = get(g:, 'vimrc_tests', {})
  if type(all) != v:t_dict || has_key(all, root)
    g:VimrcWarn('已有 g:vimrc_tests 配置，请在个人设置中修改')
    return false
  elseif !has_key(PRESETS, runner)
    g:VimrcWarn('请使用 :VimrcTestSetup 选择支持的测试运行器')
    return false
  endif
  sessions[root] = runner
  g:VimrcInfo(printf('%s · 本会话有效，Space Tn 运行当前测试', runner))
  return true
enddef

def Config(root: string): dict<any>
  var all: any = get(g:, 'vimrc_tests', {})
  if has_key(sessions, root) && type(all) == v:t_dict && !has_key(all, root)
    var name = sessions[root]
    return {[name]: PRESETS[name]}
  endif
  var runners: any = !empty(root) && type(all) == v:t_dict ? get(all, root, {}) : {}
  if type(runners) != v:t_dict
    return {}
  endif
  return filter(copy(runners), (name, argv) =>
    has_key(EXTENSIONS, name) && type(argv) == v:t_list && !empty(argv)
    && indexof(argv, (_, arg) => type(arg) != v:t_string || arg =~# '[\r\n]') < 0
    && !empty(trim(argv[0])))
enddef

def Select(runners: dict<any>, project: bool): string
  var names = keys(runners)
  if project && len(names) == 1
    return names[0]
  endif
  var ext = expand('%:e')
  filter(names, (_, name) => index(EXTENSIONS[name], ext) >= 0)
  return len(names) == 1 ? names[0] : ''
enddef

export def Debuggable(argv: list<any>): bool
  return len(argv) >= 3 && fnamemodify(argv[0], ':t') =~# '^\%(python\|pypy\)\%(\d\+\%(\.\d\+\)*\)\?$'
    && argv[1 : 2] ==# ['-m', 'pytest']
enddef

export def CanDebug(root: string): bool
  var runners = Config(root)
  return Select(runners, false) ==# 'pytest' && Debuggable(runners.pytest)
enddef

export def CanRepeat(record: dict<any>): bool
  var spec = record.test
  var argv = get(Config(record.root), spec.runner, [])
  return !empty(argv) && record.fingerprint ==# sha256(string(argv + spec.args))
enddef

# This is on the snapshot hot path. File checks and discovery belong to
# dispatch, never to redraws or incremental palette filtering.
export def State(root: string, running: bool, last: dict<any>): dict<bool>
  var runners = Config(root)
  var ready = !running && !&modified
  var file = ready && !empty(Select(runners, false))
  var positions = !empty(last) && last.phase ==# 'failed' && last.has_positions
  return {nearest: file, file: file, project: ready && !empty(Select(runners, true)),
    last: ready && !empty(last) && CanRepeat(last), results: !empty(last),
    next: positions, prev: positions}
enddef

# Keep private snapshots so editing a returned display row cannot change a
# test request. A new buffer version, path or trusted argv invalidates all
# prior selections. Current task phases are independent of the source scan.
var indexes: dict<dict<any>> = {}
var revision = 0

export def ForgetIndex(buf: number)
  if has_key(indexes, string(buf))
    remove(indexes, string(buf))
  endif
enddef

def IndexKey(root: string, runner: string, argv: list<any>): list<any>
  return [root, expand('%:p'), b:changedtick, runner, sha256(string(argv))]
enddef

# A familiar filename can select a read-only parser. No executable,
# project configuration, filesystem probe or trusted runner is involved.
def PreviewParser(relative: string): string
  if !get(g:, 'vimrc_discover_tests', true)
    return ''
  elseif relative =~# '\m\%(^\|/\)\%(test[^/]*\|[^/]*_test\)\.py$'
    return 'pytest'
  elseif relative =~# '\m_test\.go$'
    return 'go'
  elseif relative =~# '\m\.rs$'
    return 'cargo'
  elseif relative =~# '\m\%(\.spec\|\.test\|/__tests__/[^/]*\|^__tests__/[^/]*\)\.[cm]\?[jt]sx\?$'
    # Jest and Vitest share this static parser. Execution is never inferred.
    return 'jest'
  endif
  return ''
enddef

export def Index(root: string, records: list<dict<any>>, preview: bool = false): dict<any>
  if empty(root) || !g:VimrcLocalProjectSource()
    return {}
  endif
  var runners = Config(root)
  var runner = Select(runners, false)
  var prefix = root ==# '/' ? '/' : root .. '/'
  if stridx(expand('%:p'), prefix) != 0
    return {}
  endif
  var relative = strpart(expand('%:p'), strlen(prefix))
  var parser = empty(runner) && preview ? PreviewParser(relative) : runner
  if empty(parser)
    return {}
  endif
  var key = IndexKey(root, runner, get(runners, runner, []))
  var buf = string(bufnr())
  if !has_key(indexes, buf) || indexes[buf].key !=# key
    revision += 1
    indexes[buf] = {key: key, revision: revision, items: Discovery.Index(parser, relative)}
  endif
  var phases: dict<string> = {}
  var runs: dict<number> = {}
  for record in records
    if record.root !=# root || !has_key(record, 'test')
      continue
    endif
    var test = record.test
    if test.runner ==# runner && test.scope ==# 'nearest' && test.relative ==# relative
        && !has_key(phases, test.label)
        && (record.phase ==# 'running' ? record.argv ==# runners[runner] + test.args : CanRepeat(record))
      # A pass for an older file revision must not be shown as current.
      phases[test.label] = get(test, 'source_buf', 0) == bufnr() && get(test, 'source_tick', -1) == b:changedtick
        ? record.phase : 'stale'
      runs[test.label] = record.id
    endif
  endfor
  return {runner: runner, revision: indexes[buf].revision,
    items: mapnew(indexes[buf].items, (_, item) => {
      return {lnum: item.lnum, label: item.label, phase: empty(runner) ? 'setup' : get(phases, item.label, ''),
        run_id: get(runs, item.label, 0)}
    })}
enddef

def Indexed(root: string, runner: string, argv: list<any>, row: dict<any>): bool
  var snapshot = get(indexes, string(bufnr()), {})
  return !empty(snapshot) && row.runner ==# runner
    && (row.revision == 0 || row.revision == snapshot.revision)
    && snapshot.key ==# IndexKey(root, runner, argv)
    && indexof(snapshot.items, (_, item) => item.lnum == row.lnum && item.label ==# row.label) >= 0
enddef

def Saved(root: string, relative: string): bool
  var target = Results.File(root, relative)
  if empty(target) || target !=# root .. (root ==# '/' ? '' : '/') .. relative
    return false
  endif
  for info in getbufinfo({bufmodified: 1})
    if !empty(info.name) && resolve(info.name) ==# target
      return false
    endif
  endfor
  return true
enddef

# Only discovery's selector is retained. Rebuild the command from the
# current trusted configuration and reject a changed runner on repeat.
export def Plan(root: string, scope: string, last: dict<any> = {}, row: dict<any> = {}): dict<any>
  if empty(root) || !g:VimrcLocalProjectSource()
    return {error: '测试需要本地项目文件'}
  elseif &modified
    return {error: '请先保存当前文件再运行测试'}
  endif
  var runners = Config(root)
  var spec: dict<any>
  if scope ==# 'last'
    if empty(last) || last.root !=# root || !CanRepeat(last)
      return {error: '本项目没有可重跑的测试，或测试配置已变化'}
    endif
    # Keep the archived record immutable when refreshing its source revision.
    spec = copy(last.test)
    if !empty(spec.relative) && !Saved(root, spec.relative)
      return {error: '原测试文件未保存、被移动或已不在项目中'}
    endif
    if spec.runner ==# 'vitest' && !empty(spec.relative)
      var problem = Discovery.VitestPathError(root .. '/' .. spec.relative)
      if !empty(problem)
        return {error: problem}
      endif
    endif
  else
    var runner = Select(runners, scope ==# 'project')
    if empty(runner)
      return {error: '请在 g:vimrc_tests 为当前项目配置一个匹配的测试运行器'}
    endif
    spec = {runner: runner, scope: scope, relative: '', args: [], label: runner}
    if scope !=# 'project'
      var file = resolve(expand('%:p'))
      var prefix = root ==# '/' ? '/' : root .. '/'
      if stridx(file, prefix) != 0 || file =~# '[[:cntrl:]]'
        return {error: '测试文件必须位于项目内'}
      endif
      spec.relative = strpart(file, strlen(prefix))
      if !Saved(root, spec.relative)
        return {error: '请先保存本项目的测试文件'}
      endif
      if !empty(row) && (scope !=# 'nearest' || !Indexed(root, runner, runners[runner], row)
          || file !=# expand('%:p'))
        return {error: '测试或运行器已变化，请刷新后重新选择'}
      endif
      var target = Discovery.Discover(runner, spec.relative, scope, get(row, 'lnum', line('.')))
      if has_key(target, 'error')
        return target
      endif
      if empty(target.args) || (!empty(row) && row.label !=# target.label)
        return {error: '无法精确选择测试'}
      endif
      spec.args = target.args
      spec.label = strcharpart(target.label, 0, 160)
    endif
  endif
  if spec.scope ==# 'nearest'
    var full = root .. (root ==# '/' ? '' : '/') .. spec.relative
    var source = get(filter(getbufinfo({bufloaded: 1}), (_, info) => info.name ==# full), 0, {})
    spec.source_buf = get(source, 'bufnr', 0)
    spec.source_tick = get(source, 'changedtick', -1)
  endif
  return {test: spec, name: 'test:' .. spec.runner .. ':' .. spec.scope,
    argv: runners[spec.runner] + spec.args}
enddef

# Some runners exit zero when an exact filter no longer selects anything.
# In a project-wide run, packages with zero tests are expected.
export def NoMatch(spec: dict<any>, lines: list<string>): bool
  if spec.scope ==# 'project'
    return false
  endif
  if spec.runner ==# 'go'
    return indexof(lines, (_, text) => text =~# '\m^ok\s.\+\[no tests to run\]\s*$') >= 0
  elseif spec.runner ==# 'cargo'
    return indexof(lines, (_, text) => text =~# '\m^running 0 tests$') >= 0
      && indexof(lines, (_, text) => text =~# '\m^running [1-9]\d* tests\?$') < 0
  elseif spec.runner ==# 'jest' || spec.runner ==# 'vitest'
    return indexof(lines, (_, text) => text =~# '\m^\s*Tests:\?\s\+\d\+ skipped, \d\+ total\s*$'
      || text =~# '\m^\s*Tests\s\+\d\+ skipped (\d\+)\s*$') >= 0
  endif
  return false
enddef

# Normalize locations emitted by test frameworks. Returning the raw line
# keeps ordinary compiler diagnostics and pytest short tracebacks intact.
export def Location(text: string, spec: dict<any>): string
  var line = trim(text)
  if spec.runner ==# 'cargo'
    var panic = matchlist(line, '\m^thread .\{-} panicked at \(.\+\):\(\d\+\):\(\d\+\):\?$')
    if !empty(panic)
      return printf('%s:%s:%s: %s', panic[1], panic[2], panic[3], line)
    endif
  elseif spec.runner ==# 'go' && !empty(spec.relative)
    # go test prints paths relative to the package, not the working directory.
    if line =~# '\m^[^/]\+\.go:\d\+:'
      return fnamemodify(spec.relative, ':h') .. '/' .. line
    endif
  elseif spec.runner ==# 'vitest' || spec.runner ==# 'jest'
    var stack = matchlist(line, '\m^\%(at \|❯ \)\(.\{-}\):\(\d\+\):\(\d\+\))\?$')
    if !empty(stack)
      # Only strip a function label when the location is parenthesized.
      # A bare Vitest frame may start with a filename containing spaces.
      var path = line[-1] !=# ')' ? stack[1] : substitute(stack[1], '\m^.\{-} (', '', '')
      return printf('%s:%s:%s - %s', path, stack[2], stack[3], line)
    endif
  endif
  return text
enddef

# Collect positions only on request. An asynchronous run must not take over
# quickfix, read arbitrary source files or change focus as it finishes.
export def Failures(record: dict<any>): list<dict<any>>
  if record.phase !=# 'failed'
    return []
  endif
  var rows = Results.Collect(extend(copy(record), {
    lines: mapnew(record.lines, (_, text) => Location(text, record.test))}))
  var seen: dict<bool> = {}
  var unique: list<dict<any>> = []
  for row in rows
    var key = printf('%s:%d:%d', row.filename, row.lnum, row.col)
    if !has_key(seen, key)
      seen[key] = true
      row.type = 'E'
      add(unique, row)
    endif
  endfor
  return unique
enddef
