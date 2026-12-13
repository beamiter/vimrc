" Run in a real terminal after VimEnter. The timer lets normal plugin setup
" finish first. Initialization, text comparisons and logging are untimed.
set nocompatible encoding=utf-8 nomore hidden noswapfile
if !exists(':SimpleMultiAll')
  execute 'set runtimepath^=' .. fnameescape(fnamemodify(resolve(expand('<sfile>:p')), ':h:h'))
  runtime plugin/simplemulti.vim
endif

function! s:Compare(timer) abort
  let out = $SIMPLEMULTI_BENCH_OUTPUT
  let base = fnamemodify(out, ':h')
  try
    for test in json_decode(join(readfile(base .. '/cases.json')))
      execute 'edit ' .. fnameescape(base .. '/files/' .. test.name .. '.txt')
      let original = getline(1, '$')
      let replaced = map(copy(original), {_, text -> substitute(text, 'targetId', 'newTarget', 'g')})
      redraw!
      sleep 350m
      for trial in range(-3, test.runs - 1)
        normal! gg0
        redraw
        sleep 35m
        if getline(1, '$') !=# original || &modified || !empty(simplemulti#Summary())
          throw 'unexpected initial state ' .. test.name
        endif
        let start = reltime()
        SimpleMultiAll
        redraw
        let select = reltimefloat(reltime(start)) * 1000
        if get(simplemulti#Summary(), 'count', -1) != test.count
          throw 'selection count ' .. test.name
        endif

        let start = reltime()
        SimpleMultiReplace newTarget
        doautocmd <nomodeline> TextChanged
        redraw
        let edit = reltimefloat(reltime(start)) * 1000
        if getline(1, '$') !=# replaced || !&modified
          throw 'incorrect edit ' .. test.name
        endif

        let start = reltime()
        silent undo
        doautocmd <nomodeline> TextChanged
        redraw
        let undo = reltimefloat(reltime(start)) * 1000
        if getline(1, '$') !=# original || &modified
          throw 'incorrect undo ' .. test.name
        endif
        if trial >= 0
          call writefile([json_encode({'name': test.name, 'trial': trial, 'select': select,
                \ 'edit': edit, 'undo': undo, 'total': select + edit + undo})], out, 'a')
        endif
      endfor
    endfor
    call writefile([json_encode({'done': 1, 'version': split(execute('version'), "\n")[0]})], out, 'a')
  catch
    call writefile([json_encode({'error': v:exception, 'location': v:throwpoint})], out, 'a')
  endtry
  qa!
endfunction

call timer_start(1000, function('s:Compare'))
