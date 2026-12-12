vim9script

# A detached provider that leaves the requests in the test's control.
export def Create(TMP: string)
  var provider =<< trim END
    vim9script
    export def WorkbenchSupports(feature: string): bool
      return g:ready && &filetype ==# 'python'
    enddef
    export def PathToUri(path: string): string
      return 'file://' .. substitute(fnamemodify(path, ':p'), ' ', '%20', 'g')
    enddef
    export def UriToPath(uri: string): string
      return strpart(uri, 7)
    enddef
    export def OnBufOpen()
      add(g:sync, 'open')
    enddef
    export def OnTextChanged()
      add(g:sync, 'changed')
    enddef
    export def OnBufLeave()
      add(g:sync, 'flush')
    enddef
    export def SaveRequest(method: string, Cb: func, timeout: number)
      assert_equal(-1, timeout)
      if g:fail
        throw 'unavailable'
      endif
      add(g:requests, {kind: method, cb: Cb})
    enddef
  END
  var core =<< trim END
    vim9script
    export def IsRunning(): bool
      g:polls += 1
      return g:running
    enddef
    export def Request(req: dict<any>, Cb: func, timeout: number): number
      assert_equal(-1, timeout)
      if g:fail
        Cb({type: 'error', _failed: true, message: 'stopped'})
        return 0
      endif
      add(g:requests, {kind: 'range', req: req, cb: Cb})
      return req.id
    enddef
  END
  writefile(provider, TMP .. '/autoload/simplecc.vim')
  writefile(core, TMP .. '/autoload/simplecc/core.vim')
  execute 'set runtimepath^=' .. fnameescape(TMP)
  g:requests = []
  g:received = []
  g:sync = []
  g:ready = false
  g:running = false
  g:polls = 0
  g:fail = false
enddef
