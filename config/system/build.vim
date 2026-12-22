vim9script

# Build once per checkout on explicit request. A reload during a build
# retains this controller, its pending callbacks and the bounded log.
var phase = 'idle'
var log: list<string> = []
var current: job
var from_update = false
var generation = 0

def g:JVideBuilding(): bool
  return phase ==# 'running' || phase ==# 'stopping'
enddef

def Append(token: number, message: string)
  if token == generation && !empty(message)
    add(log, message)
    if len(log) > 80
      remove(log, 0)
    endif
  endif
enddef

def Finish(token: number, status: number)
  if token != generation
    return
  endif
  if phase ==# 'stopping'
    phase = 'stopped'
  elseif status != 0
    phase = 'failed'
    g:VimrcWarn(printf('构建失败（退出码 %d），运行 :JVideBuildStatus 查看日志', status))
  else
    phase = 'ready'
    g:VimrcInfo('构建完成，重启 Vim 以使用新的 jvide-daemon')
    silent doautocmd <nomodeline> User JVideBuildComplete
  endif
enddef

def g:JVideBuild(updated: bool = false)
  if g:JVideBuilding() || g:JVidePulling()
    g:VimrcInfo('JVide 正在更新或构建中')
    return
  endif
  generation += 1
  const token = generation
  log = []
  from_update = updated
  var script = g:vimrc_context.root .. '/utils/build.sh'
  if !filereadable(script) || !executable('bash') || !has('job')
    phase = 'failed'
    g:VimrcWarn('需要 bash、Vim +job 和构建脚本 ' .. script)
    return
  endif
  phase = 'running'
  g:VimrcInfo('正在构建 jvide-daemon，运行 :JVideBuildStatus 查看进度')
  try
    current = job_start(['bash', script], {
      in_io: 'null', out_mode: 'nl', err_io: 'out',
      out_cb: (_, line) => Append(token, line),
      exit_cb: (_, status) => Finish(token, status),
    })
    if job_status(current) ==# 'fail'
      Finish(token, -1)
    endif
  catch
    phase = 'failed'
    Append(token, v:exception)
    g:VimrcWarn('无法启动构建: ' .. v:exception)
  endtry
enddef

def g:JVideStopBuild(updated_only: bool = false)
  if phase ==# 'running' && (!updated_only || from_update)
    phase = 'stopping'
    job_stop(current)
  endif
enddef

def Status()
  g:VimrcInfo('jvide-daemon build ' .. phase)
  for line in log
    echomsg '  ' .. line
  endfor
enddef

def g:JVideConfigureBuild()
  augroup jvide_build
    autocmd!
    autocmd VimLeavePre * call g:JVideStopBuild()
  augroup END
enddef

command! JVideBuild call g:JVideBuild()
command! JVideBuildStatus call Status()
command! JVideBuildStop call g:JVideStopBuild()

# Preserve old mappings to the bootstrap commands.
command! VimrcBootstrapRetry call g:JVideBuild()
command! VimrcBootstrapStatus call Status()
command! VimrcBootstrapStop call g:JVideStopBuild()

g:JVideConfigureBuild()
