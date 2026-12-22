vim9script

# Preserve the public autoload API. The supervisor and transport live in JVide.
import autoload 'jvide/core.vim' as core

var state = core.New('simpletreesitter')

export def Log(msg: string)
  core.Log(state, msg)
enddef

export def LogLines(): list<string>
  return core.LogLines(state)
enddef

export def ShowLog()
  core.ShowLog(state)
enddef

export def FindExe(): string
  return core.FindExe(state)
enddef

export def ExePath(): string
  return core.ExePath(state)
enddef

export def IsRunning(): bool
  return core.IsRunning(state)
enddef

export def Ready(): bool
  return core.Ready(state)
enddef

export def Negotiated(): bool
  return core.Negotiated(state)
enddef

export def Protocol(): number
  return core.Protocol(state)
enddef

export def Caps(): dict<any>
  return core.Caps(state)
enddef

export def HasCap(name: string): bool
  return core.HasCap(state, name)
enddef

export def Setup(cfg: dict<any>)
  core.Setup(state, cfg)
enddef

export def Configure(key: string, value: any)
  core.Configure(state, key, value)
enddef

export def Send(payload: any): bool
  return core.Send(state, payload)
enddef

export def NextId(): number
  return core.NextId(state)
enddef

export def Request(req: dict<any>, Cb: func, timeout_ms: number = 0): number
  return core.Request(state, req, Cb, timeout_ms)
enddef

export def Cancel(id: number)
  core.Cancel(state, id)
enddef

export def PendingCount(): number
  return core.PendingCount(state)
enddef

export def Ensure(): bool
  return core.Ensure(state)
enddef

export def Stop(force: bool = false)
  core.Stop(state, force)
enddef

export def ClearBreaker()
  core.ClearBreaker(state)
enddef

export def Restart(): bool
  return core.Restart(state)
enddef

export def Health(): dict<any>
  return core.Health(state)
enddef

export def HealthLines(): list<string>
  return core.HealthLines(state)
enddef

export def ResetForTest()
  core.ResetForTest(state)
enddef
