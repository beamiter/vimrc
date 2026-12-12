vim9script

# A scripted feedkeys() inherits Vim9 expression parsing and can hide broken
# mappings. Drive another Vim via its input stream, outside script context.
def Press(child: job, state: string, keys: string, expected: string)
  if !empty(keys)
    ch_sendraw(job_getchannel(child), keys)
  endif
  for i in range(250)
    if filereadable(state) && get(readfile(state, '', -1), 0, '') =~# expected
      return
    endif
    if job_status(child) !=# 'run'
      break
    endif
    sleep 10m
  endfor
  throw 'After ' .. keytrans(keys) .. ' expected ' .. expected
enddef

export def Check(script: string, variable: string, steps: list<list<string>>)
  var state = tempname()
  # Keep the output channel open while sending keystrokes to the child.
  var child = job_start([v:progpath, '--not-a-term', '-Nu', g:vimrc_root .. '/.vimrc',
      '-n', '-i', 'NONE', '-S', g:vimrc_root .. '/test/vimrc_' .. script .. '.vim'], {
    env: {[variable]: state, TERM: 'dumb'},
    in_io: 'pipe', out_io: 'pipe', out_mode: 'raw', out_cb: (_, _) => 0, err_io: 'out',
  })
  try
    for step in steps
      Press(child, state, step[0], step[1])
    endfor
    writefile([], state .. '.done')
    for i in range(200)
      if job_status(child) !=# 'run'
        break
      endif
      sleep 10m
    endfor
    assert_equal(0, job_info(child).exitval)
  catch
    add(v:errors, v:throwpoint .. ' ' .. v:exception)
  finally
    if job_status(child) ==# 'run'
      job_stop(child, 'kill')
    endif
    if !empty(v:errors) && filereadable(state)
      extend(v:errors, readfile(state, '', -18))
    endif
    delete(state)
    delete(state .. '.done')
  endtry
  if !empty(v:errors)
    writefile(v:errors, '/dev/stderr')
    cquit 1
  endif
  qall!
enddef
