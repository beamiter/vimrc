vim9script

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

def CompleteHost(prefix: string, _line: string, _pos: number): list<string>
  return filter(copy(HOSTS), (_, name) => stridx(name, tolower(prefix)) == 0)
enddef

def Exited(_job: job, status: number)
  if status != 0 && !v:dying
    g:VimrcWarn(printf('宿主窗口已退出，退出码 %d。请用 jvide --doctor 检查宿主路径', status))
  endif
enddef

# The working directory is the only project data a new shell needs. Never
# send buffer contents or construct an Ex or shell command from a filename.
def Launch(name: string, directory: bool)
  if !g:VimrcLocalProjectSource(false) || !empty($SSH_CONNECTION)
      || !empty($SSH_CLIENT) || !empty($SSH_TTY)
    g:VimrcWarn('请从本地编辑窗口打开项目终端')
    return
  endif
  var host = tolower(empty(name) ? g:VimrcTerminalHost() : name)
  if index(HOSTS, host) < 0
    g:VimrcWarn('请指定宿主 ' .. join(HOSTS, ' / '))
    return
  endif
  var path = directory ? (empty(bufname()) ? getcwd() : expand('%:p:h')) : g:VimrcProjectRoot('', true)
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

if exists(':JVideTerminal') != 2
  command -nargs=? -bang -complete=customlist,CompleteHost JVideTerminal call Launch(<q-args>, '<bang>' ==# '!')
endif
