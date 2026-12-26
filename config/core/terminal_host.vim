vim9script

import '../workbench/picker_view.vim' as View
import '../workbench/inspector_card.vim' as Card

# Unlike Vim's built-in xterm, the hosted jterm entry lacks the focus
# termcodes. Vim already decodes CSI I/O and pairs these on :! and exit.
if !v:vim_did_enter && g:VimrcLocalTerminal() && &term ==# 'jterm-256color'
    && $JTERM_JVIDE_TUI ==# 'title-v1' && get(g:, 'jvide_terminal_focus', true)
    && has('mouse_sgr') && &esckeys && empty(&t_fe) && empty(&t_fd)
    && (&t_ti .. &t_te .. &t_TI .. &t_TE) !~# '1004'
    && len(split(execute('verbose set t_fe?'), "\n")) == 1
    && len(split(execute('verbose set t_fd?'), "\n")) == 1
  &t_fe = "\e[?1004h"
  &t_fd = "\e[?1004l"
endif

const HOSTS = ['anvil', 'forge', 'ember', 'frost', 'aether']

# Used on redraw. Defer directory and executable discovery until opening.
def g:VimrcCanPickTerminal(): bool
  return has('popupwin') && g:VimrcLocalTerminal() && g:VimrcLocalProjectSource(false)
enddef

def g:VimrcCanResumeTerminal(): bool
  return !&diff && !&previewwindow && empty(win_gettype()) && g:VimrcCanPickTerminal()
enddef

def g:VimrcHasLocalSessions(): bool
  return g:VimrcCanResumeTerminal() && exists('*simpleterminal#HiddenLocals')
    && (exists(':SimpleFinderFiles') == 2 || exists('*simplefinder#Pick'))
    && !empty(simpleterminal#HiddenLocals())
enddef

def g:VimrcCanCopyLocation(): bool
  if !g:VimrcLocalTerminal() || !g:VimrcLocalProjectSource() || (exists('+key') && !empty(&key))
    return false
  endif
  var path = expand('%:p')
  if !g:VimrcTerminalPath(path) || !filereadable(path)
    return false
  endif
  var target = resolve(path)
  return getftype(target) ==# 'file' && (path ==# target || g:VimrcTerminalPath(target))
enddef

# An explicit yank, independent of launching a window. No text, clipboard
# data or cursor position is passed to the child process by Launch().
def CopyLocation()
  if !g:VimrcCanCopyLocation()
    g:VimrcWarn('只可复制非敏感的本地磁盘文件位置')
    return
  endif
  # Produce one POSIX shell argument even if 'shell' is set to csh or fish.
  var path = join(split(expand('%:p'), "'", true), "'\"'\"'")
  var command = printf("jvide --tui --at %d:%d -- '%s'", line('.'), col('.'), path)
  var message = '定位命令已复制到寄存器'
  if exists('*simpleclipboard#CopyText') || exists(':SimpleCopyYank') == 2
    if simpleclipboard#CopyText(command)
      var outcome = simpleclipboard#LastCopy().outcome
      if outcome ==# 'success'
        message = '定位命令已复制到剪贴板'
      elseif index(['pending', 'queued'], outcome) >= 0
        message ..= '，剪贴板写入中'
      endif
    endif
  else
    setreg('"', command, 'v')
  endif
  if &columns >= 64
    g:VimrcInfo(message .. (&modified ? '，仅打开磁盘版本' : ''))
  else
    # Keep the picker usable without Vim's hit-enter prompt.
    echo &modified ? '已复制 · 磁盘版' : '已复制定位'
  endif
enddef

def CompleteHost(prefix: string, _line: string, _pos: number): list<string>
  return filter(copy(HOSTS), (_, name) => stridx(name, tolower(prefix)) == 0)
enddef

def Exited(_job: job, status: number)
  if status != 0 && !v:dying
    g:VimrcWarn(printf('宿主窗口已退出，退出码 %d。请用 jvide --doctor 检查宿主路径', status))
  endif
enddef

def Destination(directory: bool): string
  if !g:VimrcLocalProjectSource(false) || !empty($SSH_CONNECTION)
      || !empty($SSH_CLIENT) || !empty($SSH_TTY)
    g:VimrcWarn('请从本地编辑窗口打开项目终端')
    return ''
  endif
  return directory ? (empty(bufname()) ? getcwd() : expand('%:p:h')) : g:VimrcProjectRoot('', true)
enddef

# The working directory is the only project data a new shell needs. Never
# send buffer contents or construct an Ex or shell command from a filename.
def Launch(name: string, directory: bool, expected: string = '', embedded: bool = false)
  var path = Destination(directory)
  if empty(path)
    return
  elseif !empty(expected) && path !=# expected
    g:VimrcWarn('目标目录已变化，请重新选择终端')
    return
  endif
  if !isdirectory(path) || path =~# '[[:cntrl:]]'
    g:VimrcWarn('当前目录不存在或名称含控制字符')
    return
  endif
  if embedded
    simpleterminal#OpenLocal(path)
    return
  endif
  var host = tolower(empty(name) ? g:VimrcTerminalHost() : name)
  if index(HOSTS, host) < 0
    g:VimrcWarn('请指定宿主 ' .. join(HOSTS, ' / '))
    return
  endif
  var cli = g:jvide_root .. '/utils/jvide'
  if !has('job') || !executable(cli) || !executable('python3')
    g:VimrcWarn('打开宿主需要 Vim +job、Python 3 和 JVide 启动器')
    return
  endif
  try
    var child = job_start([cli, '--host', host, '--terminal', '--', path], {
      in_io: 'null', out_io: 'null', err_io: 'null', stoponexit: '', exit_cb: Exited,
    })
    if job_status(child) ==# 'fail'
      g:VimrcWarn('无法启动 ' .. host)
    endif
  catch
    g:VimrcWarn('无法启动 ' .. host)
  endtry
enddef

# Same precedence as utils/jvide. The picker only inspects executable
# files, leaving actual resolution and the clean child env to the launcher.
def Origin(host: string): string
  if executable(g:jvide_root .. '/target/terminals/' .. host .. '/current/' .. host)
    return '本地构建'
  endif
  return executable(host) ? 'PATH' : ''
enddef

const ROW_COLORS = [['Title', '[1-5]'], ['MoreMsg', '.*\zs当前'],
    ['Comment', '.*\zs\%(PATH\|本地\%(构建\)\?\|未找到\|缺失\)$']]
const GUIDE = ['↑↓ j/k 移动', '1–5    选中宿主', 'Tab    项目根目录 / 文件目录',
  'Enter  新开终端窗口', '双击   新开终端窗口', 'a f e  按首字母循环选中',
  'r      刷新宿主路径', '点目录 切换目标目录', '滚轮   移动', 'Esc    取消', 'F1     返回']

def Heading(menu: dict<any>)
  var actions = 'Tab 切换  Enter 新窗' .. (menu.embedded ? '  s 内嵌' : '')
  var compact = menu.embedded ? 'Tab  Enter  s 内嵌' : 'Tab  Enter'
  var extra = (menu.sessions ? '  h 会话' : '') .. (menu.location ? '  y 复制定位' : '')
  # Reserve both actions, the 1/5 counter and its padding before
  # clipping the path. Prefer whole folder names over a partial parent.
  var budget = menu.width - strwidth(compact) - 8
  if budget >= 12 + strwidth(extra)
    budget -= strwidth(extra)
  endif
  menu.name = menu.directory ? '文件目录' : '项目根目录'
  if strwidth(menu.name) > budget
    menu.name = menu.directory ? '文件' : '项目'
  endif
  var room = min([20, budget - strwidth(menu.name) - 1])
  if room >= 4
    var path = Card.Display(fnamemodify(menu.path, ':~'))
    var shown = Card.Clip(path, room, true)
    var slash = stridx(shown, '/')
    menu.name ..= ' ' .. (shown !=# path && slash >= 0 ? '…' .. strpart(shown, slash) : shown)
  endif
  menu.hints = empty(extra) ? [] : [actions .. extra .. '  r 刷新  F1  Esc',
    actions .. extra .. '  r 刷新  F1', actions .. extra .. '  F1', actions .. extra,
    compact .. extra .. '  F1', compact .. extra]
  menu.hints += [actions .. '  r 刷新  F1  Esc', actions .. '  r 刷新  F1',
    actions .. '  F1', compact .. '  r 刷新  F1', actions, compact]
    + (menu.embedded ? ['Tab s 内嵌', 'Tab s'] : ['Tab 切换'])
    + ['Tab  F1', 'Tab']
enddef

def Render(id: number, menu: dict<any>, current: number)
  if View.ShowGuide(menu, id, current)
    return
  endif
  var width = max([1, min([84, &columns - 5])])
  menu.width = width
  menu.step = 0
  menu.pressed = ''
  Heading(menu)
  var lines: list<string> = []
  for [i, host] in items(HOSTS)
    var here = host ==# menu.host
    var name = toupper(host[0]) .. host[1 :]
    var left = width < 20 ? printf('%d %s', i + 1, name) : printf('%d  %-6s', i + 1, name)
    # A running host may no longer be on PATH. Show both facts even
    # in narrow side-by-side editors.
    if here && width >= 18
      left ..= width < 20 ? ' 当前' : '  当前'
    endif
    var origin = empty(menu.rows[i]) ? '未找到' : menu.rows[i]
    if here && width < 18
      origin = '当前'
    elseif width < 24
      origin = empty(menu.rows[i]) ? '缺失' : origin ==# 'PATH' ? origin : '本地'
    endif
    add(lines, View.Aligned(left, origin, width))
  endfor
  View.MenuColors(id, ROW_COLORS)
  View.MenuList(menu, id, lines, current, max([1, &lines - 5]))
enddef

def SwitchDirectory(menu: dict<any>, id: number)
  var path = Destination(!menu.directory)
  if empty(path)
    popup_close(id)
  else
    menu.directory = !menu.directory
    menu.path = path
    Render(id, menu, line('.', id))
  endif
enddef

def Activate(menu: dict<any>, id: number, action: string)
  if action ==# 'Tab' || action ==# 'directory'
    SwitchDirectory(menu, id)
    return
  endif
  if action ==# 'y' || action ==# 'h'
    if menu.source !=# [win_getid(), bufnr(), expand('%:p')]
      popup_close(id)
      g:VimrcWarn('来源窗口已变化，请重新选择终端')
    elseif action ==# 'y' && menu.location
      CopyLocation()
    elseif action ==# 'h' && menu.sessions
      popup_close(id)
      simpleterminal#PickLocal()
    endif
    return
  endif
  var current = line('.', id)
  var host = HOSTS[current - 1]
  if action ==# 'r' || (action ==# 'Enter' && empty(Origin(host)))
    # Recheck every row after a missing launcher. A user may have installed
    # or moved another host while this menu was open.
    menu.rows = mapnew(HOSTS, (_, name) => Origin(name))
    Render(id, menu, current)
    if action ==# 'Enter'
      g:VimrcWarn(&columns >= 64 ? '未找到 ' .. host .. '，请用 jvide --doctor 检查路径，按 r 刷新'
        : '未找到，r 刷新')
    else
      var available = len(filter(copy(menu.rows), (_, origin) => !empty(origin)))
      g:VimrcInfo(printf('可用宿主 %d/%d', available, len(HOSTS)))
    endif
    return
  endif
  popup_close(id)
  if menu.source !=# [win_getid(), bufnr(), expand('%:p')]
    g:VimrcWarn('来源窗口已变化，请重新选择终端')
  else
    Launch(host, menu.directory, menu.path, action ==# 's')
  endif
enddef

def HandleKey(menu: dict<any>, id: number, event: string): bool
  if View.GuideKey(menu, id, event, menu.help)
    return true
  endif
  if index(["\<Tab>", "\<S-Tab>", "\<Left>", "\<Right>"], event) >= 0
    SwitchDirectory(menu, id)
    return true
  endif
  var key = View.MenuKey(menu, id, event ==# 'j' ? "\<Down>" : event ==# 'k' ? "\<Up>" : event)
  if key ==# "\<Esc>" || key ==# "\<C-C>" || key ==# 'q'
    popup_close(id)
  elseif key =~# '^[1-5]$'
    Render(id, menu, str2nr(key))
  elseif key =~? '^[afe]$'
    # Keep the ordering and numeric shortcuts stable. Repeating an
    # initial cycles through its matches, including unavailable hosts.
    var at = line('.', id) - 1
    for step in range(1, len(HOSTS))
      var target = (at + step) % len(HOSTS)
      if HOSTS[target][0] ==? key
        Render(id, menu, target + 1)
        break
      endif
    endfor
  elseif key ==# 'r' || (key ==# 'h' && menu.sessions) || (key ==# 'y' && menu.location)
    Activate(menu, id, key)
  elseif key ==# 's' && menu.embedded
    Activate(menu, id, 's')
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    Activate(menu, id, 'Enter')
  endif
  return true
enddef

def CloseMenu()
  if has('popupwin')
    for id in popup_list()
      if getwinvar(id, 'jvide_terminals', false)
        popup_close(id)
      endif
    endfor
  endif
enddef

def Pick(directory: bool)
  if !has('popupwin')
    g:VimrcWarn('当前 Vim 不支持弹窗，请使用 :JVideTerminal 和 Tab 补全')
    return
  endif
  CloseMenu()
  var path = Destination(directory)
  if empty(path)
    return
  endif
  var host = tolower(g:VimrcTerminalHost())
  var menu: dict<any> = {host: host, directory: directory, path: path, query: '',
    source: [win_getid(), bufnr(), expand('%:p')], rows: mapnew(HOSTS, (_, name) => Origin(name))}
  menu.Activate = Activate
  menu.heading_action = 'directory'
  menu.controls = [['Tab', ' 切换'], ['Enter', ' 新窗'], ['r', ' 刷新']]
  menu.embedded = has('terminal') && exists(':SimpleTerminalNew') == 2 && g:VimrcLocalTerminal()
  menu.sessions = g:VimrcHasLocalSessions()
  menu.location = g:VimrcCanCopyLocation()
  menu.help = copy(GUIDE)
  if menu.location
    add(menu.controls, ['y', ' 复制定位'])
    insert(menu.help, 'y      复制在新窗口定位到当前文件行列的命令', 4)
  endif
  if menu.sessions
    add(menu.controls, ['h', ' 会话'])
    insert(menu.help, 'h      查找隐藏的内嵌终端', 4)
  endif
  if menu.embedded
    add(menu.controls, ['s', ' 内嵌'])
    insert(menu.help, 's      在 Vim 内新建本地 shell', 4)
    insert(menu.help, 'F8     隐藏或恢复内嵌终端', 5)
  endif
  var id = popup_menu([''], {
    filter: function(HandleKey, [menu]), mapping: false, drag: false, wrap: false,
  })
  setwinvar(id, 'jvide_terminals', true)
  View.SetupMenu(id, menu, function(Render, [id, menu]))
  Render(id, menu, max([1, index(HOSTS, host) + 1]))
enddef

CloseMenu()
if exists(':JVideCopyLocation') != 2
  command JVideCopyLocation call CopyLocation()
endif

if exists(':JVideTerminals') != 2
  command -bang JVideTerminals call Pick('<bang>' ==# '!')
endif

if exists(':JVideTerminal') != 2
  command -nargs=? -bang -complete=customlist,CompleteHost JVideTerminal call Launch(<q-args>, '<bang>' ==# '!')
endif
