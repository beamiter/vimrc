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
def Launch(name: string, directory: bool, expected: string = '')
  var path = Destination(directory)
  if empty(path)
    return
  elseif !empty(expected) && path !=# expected
    g:VimrcWarn('目标目录已变化，请重新选择终端')
    return
  endif
  var host = tolower(empty(name) ? g:VimrcTerminalHost() : name)
  if index(HOSTS, host) < 0
    g:VimrcWarn('请指定宿主 ' .. join(HOSTS, ' / '))
    return
  endif
  if !isdirectory(path) || path =~# '[[:cntrl:]]'
    g:VimrcWarn('当前目录不存在或名称含控制字符')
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

const GUIDE = ['↑↓ j/k 移动', '1–5    选中宿主', 'Tab    项目根目录 / 文件目录',
  'Enter  新开终端窗口', '双击   新开终端窗口', '滚轮   移动', 'Esc    取消', 'F1     返回']

def Render(id: number, menu: dict<any>, current: number)
  if View.ShowGuide(menu, id, current)
    return
  endif
  var width = max([1, min([68, &columns - 5])])
  menu.width = width
  menu.step = 0
  menu.pressed = ''
  var label = menu.directory ? '文件目录' : '项目根目录'
  var path = Card.Display(fnamemodify(menu.path, ':~'))
  menu.name = width < 22 ? (menu.directory ? '文件' : '项目')
    : width < 36 ? label : label .. ' ' .. Card.Clip(path, min([20, width - 30]), true)
  menu.hints = ['Tab 切换  Enter 打开  F1  Esc', 'Tab 切换  Enter  F1', 'Tab 切换  F1', 'Tab 切换', 'Tab']
  var lines: list<string> = []
  for [i, host] in items(HOSTS)
    var here = host ==# menu.host
    var name = toupper(host[0]) .. host[1 :]
    var left = printf('%d  %-6s', i + 1, name)
    # 9 cells for the numbered name, 6 for 当前 and up to 8 for origin,
    # plus a separator. Keep the current host visible on small splits.
    if here && width >= 24
      left ..= '  当前'
    endif
    var origin = empty(menu.rows[i]) ? '未找到' : menu.rows[i]
    if here && width < 24
      origin = '当前'
    elseif width < 19
      origin = empty(menu.rows[i]) ? '缺失' : origin ==# 'PATH' ? origin : '本地'
    endif
    add(lines, View.Aligned(left, origin, width))
  endfor
  View.MenuColors(id, [['Title', '[1-5]'], ['MoreMsg', '.*\zs当前'],
    ['Comment', '.*\zs\%(PATH\|本地\%(构建\)\?\|未找到\|缺失\)$']])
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

def HandleKey(menu: dict<any>, id: number, event: string): bool
  if View.GuideKey(menu, id, event, GUIDE)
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
  elseif key ==# "\<CR>" || key ==# "\<kEnter>"
    var host = HOSTS[line('.', id) - 1]
    popup_close(id)
    if menu.source !=# [win_getid(), bufnr(), expand('%:p')]
      g:VimrcWarn('来源窗口已变化，请重新选择终端')
    elseif empty(Origin(host))
      g:VimrcWarn('未找到 ' .. host .. '，请用 jvide --doctor 检查宿主路径')
    else
      Launch(host, menu.directory, menu.path)
    endif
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
  menu.Switch = SwitchDirectory
  var id = popup_menu([''], {
    filter: function(HandleKey, [menu]), mapping: false, drag: false, wrap: false,
  })
  setwinvar(id, 'jvide_terminals', true)
  View.SetupMenu(id, menu, function(Render, [id, menu]))
  Render(id, menu, max([1, index(HOSTS, host) + 1]))
enddef

CloseMenu()
if exists(':JVideTerminals') != 2
  command -bang JVideTerminals call Pick('<bang>' ==# '!')
endif

if exists(':JVideTerminal') != 2
  command -nargs=? -bang -complete=customlist,CompleteHost JVideTerminal call Launch(<q-args>, '<bang>' ==# '!')
endif
