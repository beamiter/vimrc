vim9script

# The caller verifies the saved buffer and root, and supplies a trusted base
# argv. Only return selector arguments. Never evaluate source or run a job.
const NOT_FOUND = '光标不在可识别的测试中'
const NO_TESTS = '当前文件中未找到可单独运行的测试'

# Track quoted spans even after an assignment or prefix such as r""".
# Delimiters in a comment or another string do not change the active span.
def PythonQuote(text: string, previous: string): string
  var stop = previous
  var pos = 0
  while pos < strlen(text)
    var token = matchstrpos(text, empty(stop) ? '[#''"]' : '\\.\|' .. stop, pos)
    if token[1] < 0
      break
    endif
    pos = token[2]
    if empty(stop)
      if token[0] ==# '#'
        break
      endif
      stop = token[0]
      if strpart(text, token[1], 3) ==# repeat(stop, 3)
        stop = repeat(stop, 3)
        pos += 2
      endif
    elseif token[0] ==# stop
      stop = ''
    endif
  endwhile
  return stop
enddef

def PythonNode(): string
  var stack: list<dict<any>> = []
  var quote = ''
  for text in getline(1, line('.'))
    var continuation = !empty(quote)
    quote = PythonQuote(text, quote)
    if continuation || text =~# '^\s*\%(#\|$\)'
      continue
    endif
    var indent = strlen(matchstr(text, '^\s*'))
    while !empty(stack) && stack[-1].indent >= indent
      remove(stack, -1)
    endwhile
    var decl = matchlist(text, '^\s*\%(async\s\+\)\?\(class\|def\)\s\+\([a-zA-Z_]\w*\)\s*[:(]')
    if !empty(decl)
      add(stack, {indent: indent, name: decl[2], kind: decl[1]})
    endif
  endfor
  var names: list<string> = []
  for entry in stack
    add(names, entry.name)
    if entry.kind ==# 'def'
      return entry.name =~# '^test' ? join(names, '::') : ''
    endif
  endfor
  return ''
enddef

# Hide delimiters in quoted values and comments before counting nesting.
# Rust lifetimes are not quotes. Backtick strings and block comments can
# continue across rows. This scan is independent of syntax highlighting.
const QUOTED = '`[^`]*`\|"\%([^"\\]\|\\.\)*"\|''\%([^''\\]\|\\.\)*'''
def Code(text: string, state: dict<string>): string
  var pos = 0
  var code = ''
  while pos < strlen(text)
    if !empty(state.stop)
      var stop = stridx(text, state.stop, pos)
      if stop < 0
        break
      endif
      pos = stop + strlen(state.stop)
      state.stop = ''
    endif
    var token = matchstrpos(text, '\m//\|/\*\|' .. QUOTED .. '\|`', pos)
    if token[1] < 0
      return code .. strpart(text, pos)
    endif
    code ..= strpart(text, pos, token[1] - pos) .. ' '
    if token[0] ==# '//'
      break
    elseif token[0] ==# '/*'
      state.stop = '*/'
    elseif token[0] ==# '`'
      state.stop = '`'
    endif
    pos = token[2]
  endwhile
  return code
enddef

# The JS runners match a path from describe() to test().
# Interpolated and computed names cannot safely be turned into selectors.
def JsTitle(text: string): string
  var literal = matchstr(text, '\m^\s*\zs\%(' .. QUOTED .. '\)\ze\s*,')
  if empty(literal) || (literal[0] ==# '`' && stridx(literal, '${') >= 0)
      || literal =~# '\\[^`''"\\]'
    return ''
  endif
  return substitute(literal[1 : -2], '\\\(.\)', '\1', 'g')
enddef

def JavascriptPath(): list<string>
  var path: list<dict<any>> = []
  var depth = 0
  var state = {stop: ''}
  var row = 0
  const CALL = '^\s*\(describe\|test\|it\)\%(\.\%(only\|skip\|concurrent\)\)*\s*('
  for text in getline(1, line('.'))
    row += 1
    var code = Code(text, state)
    var call = matchlist(code, CALL)
    if !empty(call)
      add(path, {depth: depth, name: JsTitle(strpart(text, matchend(text, CALL))), kind: call[1]})
    endif
    if row == line('.')
      break
    endif
    depth += count(code, '(') - count(code, ')')
    while !empty(path) && path[-1].depth >= depth
      remove(path, -1)
    endwhile
  endfor
  if empty(path) || path[-1].kind ==# 'describe' || indexof(path, (_, item) => empty(item.name)) >= 0
    return []
  endif
  return mapnew(path, (_, item) => item.name)
enddef

# Keep the path to inline Rust modules and the enclosing test independent
# of indentation. Only test annotations, never ordinary functions, qualify.
def Functions(rust: bool, nearest: bool): list<string>
  var state = {stop: ''}
  var names: list<string> = []
  var blocks: list<string> = []
  var active = 0
  var header = ''
  var start = 0
  var row = 0
  var target = line('.')
  for raw in getline(1, nearest ? min([line('$'), target + 32]) : line('$'))
    row += 1
    if nearest && row == target && active > 0
      return [names[-1]]
    endif
    var code = trim(Code(raw, state))
    if !rust && empty(blocks) && code =~# '^func\s'
      header = ''
    endif
    var pos = 0
    while pos < strlen(code)
      var token = matchstrpos(code, '[{};]', pos)
      var part = trim(strpart(code, pos, token[1] < 0 ? strlen(code) : token[1] - pos))
      if !empty(part)
        if empty(header)
          start = row
        endif
        header ..= ' ' .. part
        if strlen(header) > 16384
          return []
        endif
      endif
      if token[1] < 0
        break
      endif
      if token[0] ==# '{'
        var name = ''
        var mod = ''
        if rust
          mod = matchstr(header, '\<mod\s\+\zs\w\+\ze$')
          if header =~# '#\s*\[\s*\%(\w\+::\)*test\s*\%(\]\|(\)'
            name = matchstr(header, '\<fn\s\+\zs\w\+\ze\s*(')
          endif
        elseif empty(blocks)
          name = matchstr(header, '^\s*func\s\+\zsTest\w*\ze\s*(')
          if name =~# '^Test[a-z]' || name ==# 'TestMain'
            name = ''
          endif
        endif
        if !empty(name)
          var full = join(filter(copy(blocks), (_, value) => !empty(value)) + [name], '::')
          if nearest && start <= target && row >= target
            return [full]
          endif
          add(names, full)
          active = len(blocks) + 1
        endif
        if len(blocks) >= 128 || len(names) > 512
          return []
        endif
        add(blocks, mod)
      elseif token[0] ==# '}' && !empty(blocks)
        if len(blocks) == active
          active = 0
        endif
        remove(blocks, -1)
      endif
      pos = token[2]
      header = ''
    endwhile
  endfor
  return nearest ? [] : names
enddef

def Go(relative: string, nearest: bool): dict<any>
  if relative !~# '_test\.go$' || stridx(relative, '...') >= 0
    return {error: '请在 Go 的 _test.go 文件中运行测试'}
  endif
  var names = Functions(false, nearest)
  if empty(names)
    return {error: nearest ? NOT_FOUND : NO_TESTS}
  endif
  var directory = fnamemodify(relative, ':h')
  var pattern = len(names) == 1 ? names[0] : '(' .. join(names, '|') .. ')'
  return {args: ['-run', '^' .. pattern .. '$', directory ==# '.' ? '.' : './' .. directory],
    label: nearest ? names[0] : relative}
enddef

def Cargo(relative: string, nearest: bool): dict<any>
  var target: list<string> = []
  var prefix = ''
  var integration = matchlist(relative, '^tests/\(\w[[:alnum:]_-]*\)\%(/main\)\?\.rs$')
  var bin = matchlist(relative, '^src/bin/\(\w[[:alnum:]_-]*\)\%(/main\)\?\.rs$')
  if !empty(integration)
    target = ['--test', integration[1]]
  elseif !empty(bin)
    target = ['--bin', bin[1]]
  elseif relative ==# 'src/main.rs'
    # --bins is ambiguous in a package with additional binary targets.
    if isdirectory(expand('%:p:h') .. '/bin')
      return {error: '此项目有多个二进制目标，请在 Cargo 中指定 --bin'}
    endif
    target = ['--bins']
  elseif relative =~# '^src/\%(\w\+/\)*\w\+\.rs$' && relative !~# '^src/bin/'
    target = ['--lib']
    if relative !=# 'src/lib.rs'
      var module = substitute(relative[4 : -4], '/mod$', '', '')
      prefix = substitute(module, '/', '::', 'g') .. '::'
    endif
  else
    return {error: '无法确定 Cargo 测试目标'}
  endif
  var names = mapnew(Functions(true, nearest), (_, name) => prefix .. name)
  if empty(names)
    return {error: nearest ? NOT_FOUND : NO_TESTS}
  endif
  # libtest accepts several exact names after --. Never send an empty filter.
  return {args: target + ['--', '--exact'] + names, label: nearest ? names[0] : relative}
enddef

# Even an absolute filename is a case-insensitive substring to Vitest.
# Check only direct siblings at dispatch time. Returning -1 from readdir's
# filter stops enumeration without materializing or sorting a directory.
export def VitestPathError(path: string): string
  if !filereadable(path)
    return ''
  endif
  var base = fnamemodify(path, ':t')
  var needle = tolower(base)
  var scanned = 0
  var problem = ''
  try
    readdir(fnamemodify(path, ':h'), (name) => {
      scanned += 1
      if scanned > 2048
        problem = '同目录条目超过 2048 个，无法确认 Vitest 只运行当前文件'
      elseif name !=# base && stridx(tolower(name), needle) >= 0
        problem = 'Vitest 也会匹配同目录中的其他文件，请先区分文件名'
      endif
      return empty(problem) ? 0 : -1
    }, {sort: 'none'})
  catch /^Vim/
    return '无法检查 Vitest 测试文件所在目录'
  endtry
  return problem
enddef

export def Discover(runner: string, relative: string, scope: string): dict<any>
  if index(['file', 'nearest'], scope) < 0 || !g:VimrcLocalProjectSource()
      || empty(relative) || relative =~# '^[-@/]\|[[:cntrl:]\\]\|::\|\%(^\|/\)\.\{0,2}\%(/\|$\)'
    return {error: '请选择本地项目内的测试文件'}
  endif
  if line('$') > 20000 || line2byte(line('$') + 1) > 1048576
    return {error: '测试文件过大，无法安全定位'}
  endif
  var nearest = scope ==# 'nearest'
  var result: dict<any>
  if runner ==# 'pytest' && relative =~# '\.py$'
    var node = nearest ? PythonNode() : ''
    if nearest && empty(node)
      return {error: NOT_FOUND}
    endif
    result = {args: [relative .. (nearest ? '::' .. node : '')], label: nearest ? node : relative}
  elseif runner ==# 'go'
    result = Go(relative, nearest)
  elseif runner ==# 'cargo'
    result = Cargo(relative, nearest)
  elseif index(['jest', 'vitest'], runner) >= 0 && relative =~# '\.[cm]\?[jt]sx\?$'
    if runner ==# 'vitest'
      var problem = VitestPathError(resolve(expand('%:p')))
      if !empty(problem)
        return {error: problem}
      endif
    endif
    var parts = nearest ? JavascriptPath() : []
    if nearest && empty(parts)
      return {error: NOT_FOUND}
    endif
    # Vitest treats even absolute paths as substrings. Limit its scan to
    # the source directory so a nested copy cannot match the same suffix.
    var args = runner ==# 'jest' ? ['--runTestsByPath', relative]
      : ['--dir', fnamemodify(relative, ':h'), '--exclude', '**/*/*', relative]
    if nearest
      # Vitest 5 separates suite names with " > ", earlier versions
      # and Jest with a space. Escape test data before adding separators.
      var pattern = mapnew(parts, (_, part) => escape(part, '\.^$*+?()[]{}|'))
      extend(args, ['-t', '^' .. join(pattern, runner ==# 'jest' ? ' ' : ' (?:> )?') .. '$'])
    endif
    result = {args: args, label: nearest ? join(parts, ' ') : relative}
  else
    return {error: '测试运行器与当前文件不匹配'}
  endif
  if !has_key(result, 'error') && (len(result.args) > 512 || strlen(join(result.args)) > 32768
      || result.label =~# '[[:cntrl:]]')
    return {error: '测试选择范围过大或名称含有控制字符'}
  endif
  return result
enddef
