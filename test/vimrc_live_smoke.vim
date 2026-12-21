vim9script

# 只有真正启动完的普通模式会话才测得到的两件事：
#   - Ex 模式下 mode() 恒为 ce，依赖 Visual 模式的行为测不了；
#   - VimEnter 之后重新 source vimrc，SimplePlug 才会把插件脚本再 source 一遍。
# 所以正文挂在 VimEnter 上，而不是直接写在这个 -S 脚本里。
#
# 没有终端时 Vim 从 stdin 读按键，读到 EOF 就在 VimEnter 之前退出了；调用方
# 因此要给一个开着却没有数据的 stdin（见 utils/check.sh）。正文整个包在 try
# 里，保证断言失败或抛错之后仍然走到退出。

set nomore

def YankProps(): list<dict<any>>
  return prop_list(1, {types: ['SimpleEditYank'], end_lnum: line('$')})
enddef

def ErrorMessages(): list<string>
  return split(execute('messages'), "\n")
    ->filter((_, line) => line =~# '^E\d\+:')
enddef

def CheckReviewKeys()
  # Vim can resolve an entire queued <Space>jj as SimpleMotion even with
  # <nowait>. The single-letter alternative is unambiguous in a macro.
  var dir = tempname()
  mkdir(dir, 'p')
  try
    for name in ['a.txt', 'b.txt', 'c.txt']
      writefile(['saved'], dir .. '/' .. name)
      execute 'silent hide edit ' .. fnameescape(dir .. '/' .. name)
      setline(1, 'changed')
    endfor
    VimrcChanges
    feedkeys('xjjxs', 'xt')
    assert_match('确认保存', getline(2))
    assert_equal(5, line('$'))
    assert_match('a.txt', getline(4))
    assert_match('c.txt', getline(5))
    feedkeys('d]f', 'xt')
    assert_equal('vimrcdiskdiff', &filetype)
    assert_equal('c.txt', get(b:, 'vimrc_diff_name', ''))
    feedkeys('qq', 'xt')
    assert_equal('changed', getline(1))
    assert_equal(['saved'], readfile(dir .. '/c.txt'))
  finally
    delete(dir, 'rf')
  endtry
enddef

def CheckSuiteActions()
  var source = win_getid()
  var pos = getpos('.')
  var item = {bufnr: bufnr(), lnum: 2, text: 'match'}
  setqflist([], ' ', {title: 'before', items: [item]})
  setqflist([], ' ', {title: 'after', items: [item]})
  feedkeys(g:mapleader .. "qhbefore\<CR>", 'xt')
  assert_equal(source, win_getid())
  assert_equal(pos, getpos('.'))
  assert_equal('before', getqflist({title: 0}).title)
  assert_true(getqflist({winid: 0}).winid > 0)
  silent! cclose
  silent! cnewer
  assert_equal('after', getqflist({title: 0}).title)
  setqflist([], 'f')

  # Older pinned plugin snapshots lack these commands.
  if exists(':SimpleMultiFilter') == 2 && exists(':SimpleMultiSearch') == 2
    @/ = '^[ot][nw][eo]$'
    feedkeys(g:mapleader .. 'xs', 'xt')
    assert_equal([1, 2], simplemulti#SelectionLines())
    feedkeys(g:mapleader .. "xftwo\<CR>", 'xt')
    assert_equal([2], simplemulti#SelectionLines())
    if exists(':SimpleMultiUndo') == 2 && !empty(maparg('<Plug>(simpleedit-move-selections-up)', 'n'))
      feedkeys(g:mapleader .. 'xU', 'xt')
      assert_equal([1, 2], simplemulti#SelectionLines())
      feedkeys(g:mapleader .. 'xJ', 'xt')
      assert_equal(['three', 'one', 'two'], getline(1, 3))
      assert_equal([2, 3], simplemulti#SelectionLines())
      feedkeys(g:mapleader .. 'xK', 'xt')
      assert_equal(['one', 'two', 'three'], getline(1, 3))
      assert_equal([1, 2], simplemulti#SelectionLines())
    endif
    SimpleMultiClear
    if exists(':SimpleMultiUnique') == 2 && exists(':SimpleMultiLines') == 2
      setline(1, ['  item 1', 'item 1', 'item 2'])
      SimpleMultiSearch item
      feedkeys(g:mapleader .. 'xL' .. g:mapleader .. 'xu', 'xt')
      assert_equal(['item 1', 'item 2'], simplemulti#SelectionTexts())
      SimpleMultiClear
      if exists(':SimpleMultiFromLoclist') == 2 && exists(':SimpleMultiTransform') == 2
        setline(1, ['api_one', 'api_two', 'label'])
        SimpleMultiSearch \w\+
        feedkeys(g:mapleader .. 'xq', 'xt')
        SimpleMultiClear
        LLFilter ^api_
        LLToQF
        QFToLL
        assert_true(index(g:VimrcWorkbenchCapabilities(), 'simple_multi_restore') >= 0)
        feedkeys(g:mapleader .. 'xQ', 'xt')
        assert_equal(['api_one', 'api_two'], simplemulti#SelectionTexts())
        VimrcAction simple_multi_upper
        assert_equal(['API_ONE', 'API_TWO', 'label'], getline(1, 3))
        assert_equal(-1, index(g:VimrcWorkbenchCapabilities(), 'simple_multi_restore'))
        assert_equal(source, win_getid())
        SimpleMultiClear
        if index(simplemulti#CompleteTransform('snake', '', 0), 'snake') >= 0
          setline(1, ['中文 getHTTPServer2ID getHTTPServer2ID', 'other', 'label'])
          SimpleMultiSearch getHTTPServer2ID
          feedkeys(g:mapleader .. "xT snake\<CR>", 'xt')
          assert_equal('中文 get_http_server2_id get_http_server2_id', getline(1))
          assert_equal(source, win_getid())
          SimpleMultiClear
        endif
        silent! lclose
        silent! cclose
        setloclist(0, [], 'f')
        setqflist([], 'f')
      endif
      setline(1, ['one', 'two', 'three'])
    endif
  endif
  if exists(':SimplePairsChange') == 2
    setline(1, '中(one)')
    cursor(1, 5)
    feedkeys(g:mapleader .. "cR( [\<CR>", 'xt')
    assert_equal('中[one]', getline(1))
    feedkeys(g:mapleader .. "cU[\<CR>", 'xt')
    assert_equal('中one', getline(1))
    setline(1, 'one')
  endif
  assert_equal([], ErrorMessages())
enddef

def CheckNumberedDiff()
  if exists(':SimpleMultiNumber') != 2 || exists(':SimpleEditAlign') != 2
    return
  endif
  silent hide enew
  var original = ['id=?', 'identifier=?', 'type=?']
  setline(1, original)
  var source = [win_getid(), bufnr()]
  feedkeys(g:mapleader .. 'fM', 'xt')
  SimpleMultiSearch ?
  feedkeys(g:mapleader .. 'xN', 'xt')
  assert_equal(['id=1', 'identifier=2', 'type=3'], getline(1, '$'))
  feedkeys('ggV2j' .. g:mapleader .. 'cE', 'xt')
  var aligned = ['id        =1', 'identifier=2', 'type      =3']
  assert_equal(aligned, getline(1, '$'))
  feedkeys(g:mapleader .. 'fV', 'xt')
  assert_equal('vimrcdiskdiff', &filetype)
  if &filetype ==# 'vimrcdiskdiff'
    assert_equal(original, getbufline(winbufnr(1), 1, '$'))
    assert_equal(aligned, getline(1, '$'))
    feedkeys('q', 'xt')
  endif
  assert_equal(source, [win_getid(), bufnr()])
  feedkeys(g:mapleader .. 'fX', 'xt')
  assert_false(exists('t:vimrc_compare_left'))
  assert_equal(aligned, getline(1, '$'))
  assert_equal([], ErrorMessages())
enddef

def CheckRecordEditing()
  if exists(':SimpleMultiAdjust') != 2 || exists(':SimpleEditSortField') != 2
    return
  endif
  silent hide enew
  var original = ['甲 item10 009', '乙 item2 003', '丙 item02 007']
  setline(1, original)
  var source = [win_getid(), bufnr()]
  SimpleMultiSearch \d\+$
  feedkeys(g:mapleader .. 'x+', 'xt')
  var adjusted = ['甲 item10 010', '乙 item2 004', '丙 item02 008']
  assert_equal(adjusted, getline(1, '$'))
  cursor(1, 5)
  feedkeys(g:mapleader .. 'cF', 'xt')
  assert_equal([adjusted[1], adjusted[2], adjusted[0]], getline(1, '$'))
  assert_equal(3, line('.'))
  feedkeys('u', 'xt')
  assert_equal(adjusted, getline(1, '$'))
  feedkeys('u', 'xt')
  assert_equal(original, getline(1, '$'))
  assert_equal(source, [win_getid(), bufnr()])
  assert_equal([], ErrorMessages())
enddef

def CheckSearchSelections()
  if exists(':SimpleMultiFromQuickfix') != 2 || !executable('rg')
      || !has('job') || !has('channel')
    return
  endif
  var root = tempname()
  var source = win_getid()
  var original = ['开头😀猫x，猫x', '保留', '尾猫x']
  var target = root .. '/当前文件.txt'
  var open = g:vimrc_grep_open
  mkdir(root .. '/.git', 'p')
  try
    # Under -V1, the automatic :copen message and asynchronous summary
    # together trigger a hit-enter prompt on the noninteractive stdin.
    g:vimrc_grep_open = 0
    writefile(original, target)
    writefile(['另一个猫x'], root .. '/other.txt')
    execute 'silent hide edit ' .. fnameescape(target)
    cursor(2, 1)
    VimrcGrep! 猫x
    for i in range(500)
      if g:vimrc_grep_state.phase !=# 'running'
        break
      endif
      sleep 10m
    endfor
    assert_equal('done', g:vimrc_grep_state.phase)
    assert_equal(3, len(getqflist()), 'one project result per matching line')
    assert_equal(source, win_getid())
    feedkeys(g:mapleader .. 'xg', 'xt')
    assert_equal(['猫x', '猫x', '猫x'], simplemulti#SelectionTexts())
    assert_equal([1, 3], simplemulti#SelectionLines())
    assert_equal([2, 1], getcurpos()[1 : 2])
    VimrcAction simple_multi_upper
    assert_equal(['开头😀猫X，猫X', '保留', '尾猫X'], getline(1, '$'))
    silent undo
    doautocmd <nomodeline> TextChanged
    assert_equal(original, getline(1, '$'))

    silent QFToLL
    feedkeys(g:mapleader .. 'xG', 'xt')
    assert_equal(['猫x', '猫x', '猫x'], simplemulti#SelectionTexts())
    # The second result line still matches. Neither shortcut may silently
    # install a partial selection when the first source line has changed.
    setline(1, '开头😀猫x，已改')
    SimpleMultiSearch 保留
    var before = simplemulti#SelectionSnapshot()
    for key in ['xg', 'xG']
      feedkeys(g:mapleader .. key, 'xt')
      assert_equal(before, simplemulti#SelectionSnapshot(), key)
      assert_equal(['保留'], simplemulti#SelectionTexts())
    endfor
    assert_equal(source, win_getid())
    assert_equal([], ErrorMessages())
  finally
    VimrcGrepStop
    g:vimrc_grep_open = open
    silent! lclose
    silent! cclose
    setloclist(0, [], 'f')
    setqflist([], 'f')
    if bufnr(target) > 0
      execute 'silent bwipeout! ' .. bufnr(target)
    endif
    delete(root, 'rf')
  endtry
enddef

def CheckTaskHistory()
  var root = tempname()
  mkdir(root .. '/.git', 'p')
  try
    writefile(['one', 'two'], root .. '/source.txt')
    execute 'silent hide edit ' .. fnameescape(root .. '/source.txt')
    var source = win_getid()
    g:vimrc_tasks = {}
    g:vimrc_tasks[root] = {check: ['printf', '%s\n', 'source.txt:2:1: warning: fixture']}
    VimrcTask check
    for i in range(300)
      if !g:VimrcTaskState().running
        break
      endif
      sleep 10m
    endfor
    assert_equal('done', g:VimrcTaskState().phase)
    feedkeys(g:mapleader .. "tHcheck\<CR>", 'xt')
    assert_equal('vimrctask', &filetype)
    assert_match('check', getline(1))
    normal Q
    assert_equal('warning: fixture', getqflist()[0].text)
    cclose
    normal q
    assert_equal(source, win_getid())
    setqflist([], 'f')
  finally
    unlet! g:vimrc_tasks
    delete(root, 'rf')
  endtry
enddef

def CheckQuickOpen()
  # Older pinned SimpleFinder versions do not accept prefilled buffer queries.
  if !get(g:, 'simplefinder_initial_query', 0)
    return
  endif
  var root = tempname()
  mkdir(root, 'p')
  var original_root = g:simplefinder_root
  var saved = getreginfo('a')
  try
    var first = root .. '/quick-origin.txt'
    var second = root .. '/guide 中文:42'
    writefile(['first', 'second', '中 origin'], first)
    writefile(['first', '中 target'], second)
    g:simplefinder_root = root
    execute 'silent hide edit ' .. fnameescape(first)
    var source = win_getid()

    # Start cold to exercise the request queued during daemon negotiation.
    # The pinned offline gate builds only SimplePlug. Its buffer picker
    # still exercises opening a split directly from the popup filter.
    SimpleFinderStop
    if empty(simplefinder#core#FindExe())
      execute 'silent hide edit ' .. fnameescape(second)
    else
      VimrcGo
      feedkeys('g', 'xt')
      assert_equal('SimpleFinder', bufname(), 'file key opens a Finder split')
      if bufname() !=# 'SimpleFinder'
        return
      endif
      assert_match('> g', getline(2))
      setreg('a', 'uide 中文::42:2:5')
      feedkeys("\<C-y>a\<CR>", 'xt')
      for i in range(300)
        if bufname() !=# 'SimpleFinder'
          break
        endif
        sleep 10m
      endfor
      assert_equal([source, second, 2, 5], [win_getid(), expand('%:p'), line('.'), col('.')])
      if bufname() ==# 'SimpleFinder'
        feedkeys("\<Esc>", 'xt')
        return
      endif
    endif

    VimrcGo
    feedkeys("%quick-origin:3:5\<CR>", 'xt')
    assert_equal([source, first, 3, 5], [win_getid(), expand('%:p'), line('.'), col('.')])
    VimrcGo %guide 中文::42:2:5
    assert_match('guide 中文:42:2:5', getline(4))
    feedkeys("\<CR>", 'xt')
    assert_equal([source, second, 2, 5], [win_getid(), expand('%:p'), line('.'), col('.')])
    assert_equal([], ErrorMessages())
  finally
    setreg('a', saved)
    g:simplefinder_root = original_root
    delete(root, 'rf')
  endtry
enddef

def Run()
  assert_equal(1, v:vim_did_enter)
  assert_equal(1, get(g:, 'vimrc_plugins_ready', 0))

  enew
  setline(1, ['one', 'two', 'three'])

  # 真正的 yank 照常反显。
  normal! ggyy
  assert_equal(1, len(YankProps()))
  SimpleEditClearYank

  # 'clipboard' 的 autoselect 在 Visual 模式里触发 TextYankPost，且不更新
  # '[ / ']：此刻两个 mark 还指着上面 yy 的第 1 行，不能把它重新反显。鼠标三击
  # 刚打开的文件时，这两个 mark 是首行到末行，整屏都会被反显。
  execute "normal! jV\<Cmd>doautocmd TextYankPost\<CR>\<Esc>"
  assert_equal([], YankProps())

  # <leader>vr：重新 source 之后插件的自动命令、命令补全都必须照常工作。
  messages clear
  execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
  doautocmd <nomodeline> CursorHold
  doautocmd <nomodeline> FocusGained
  doautocmd <nomodeline> User SimpleRemoteBufferRead
  assert_true(index(getcompletion('SimpleCCInstall ', 'cmdline'), 'pyright') >= 0)
  assert_equal([], ErrorMessages())

  # A real plugin command can modify text or open a split after the popup
  # closes. No stale focus, text lock, or SimpleWhichKey prefix may interfere.
  setlocal commentstring=#%s
  cursor(1, 1)
  var source = win_getid()
  feedkeys(g:mapleader .. "vA切换当前行注释\<CR>", 'xt')
  assert_match('^#', getline(1))
  assert_equal(source, win_getid())
  VimrcActions simple_comment
  feedkeys("\<CR>", 'xt')
  assert_equal('one', getline(1))
  VimrcActions simple_finder_lines
  feedkeys("\<CR>", 'xt')
  assert_equal('SimpleFinder', bufname())
  feedkeys("\<Esc>", 'xt')
  assert_equal(source, win_getid())
  assert_equal([], ErrorMessages())

  CheckSuiteActions()
  if exists(':SimpleCommentAdd') == 2 && exists(':SimpleEditUnicodeInfo') == 2
    cursor(1, 1)
    feedkeys('Vj' .. g:mapleader .. 'c+', 'xt')
    assert_match('^#', getline(2))
    feedkeys(g:mapleader .. 'c+', 'xt')
    assert_notmatch('#.*#', getline(1))
    cursor(1, 1)
    feedkeys('Vj' .. g:mapleader .. 'c-', 'xt')
    assert_equal(['one', 'two'], getline(1, 2))
  endif
  if !empty(maparg('<Plug>(simplepairs-surround-lines)', 'x'))
    cursor(1, 1)
    feedkeys('Vj' .. g:mapleader .. 'cW[', 'xt')
    assert_equal(['[one]', '[two]'], getline(1, 2))
  endif

  # 标签栏里只有标签：点击区域的标记不能被当成文本画出来。
  badd live_smoke_other.txt
  var drawn = simpleline#Tabline()
    ->substitute('%#[^#]*#', '', 'g')
    ->substitute('%\d*\[[^\]]*\]', '', 'g')
  assert_notmatch('TablineClick', drawn)
  CheckTaskHistory()
  CheckReviewKeys()
  CheckQuickOpen()
  CheckSearchSelections()
  CheckNumberedDiff()
  CheckRecordEditing()
enddef

def g:VimrcLiveSmoke()
  try
    Run()
  catch
    add(v:errors, v:throwpoint .. ': ' .. v:exception)
  endtry
  if !empty(v:errors)
    writefile(v:errors, $VIMRC_TEST_ERRORS)
    cquit 1
  endif
  qall!
enddef

autocmd VimEnter * ++once ++nested call g:VimrcLiveSmoke()
