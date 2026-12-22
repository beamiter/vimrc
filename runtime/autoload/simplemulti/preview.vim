vim9script

# Only lives while input() owns the command line. The buffer, its properties
# and its undo history remain untouched until the user confirms the edit.
var prompt: dict<any> = {}
var popup = 0

def Close()
  if popup > 0
    popup_close(popup)
    popup = 0
  endif
enddef

def Snippet(text: string, col: number, width: number): string
  # Center the excerpt around the first edit even on a minified line. Limit
  # the substring before translating tabs and controls for the terminal.
  var char = col > strlen(text) ? strchars(text, true) : charidx(text, col - 1)
  var start = max([0, char - width / 4])
  var left = start > 0 ? '…' : ''
  var part = strcharpart(text, start, width + 1, true)
  var result = left
  var cells = strdisplaywidth(left)
  for c in split(part, '\zs')
    var safe = c ==# "\t" ? '  ' : strtrans(c)
    cells += strdisplaywidth(safe)
    if cells >= width
      return result .. '…'
    endif
    result ..= safe
  endfor
  return result
enddef

def Draw()
  if empty(prompt) || getcmdtype() !=# '@' || getcmdline() ==# ''
      || bufnr() != prompt.buf || win_getid() != prompt.win
      || b:changedtick != prompt.tick || !&l:modifiable || &l:readonly
      || get(b:, 'simplemulti_state', {}) isnot prompt.state
      || prompt.state.items != prompt.items || &columns < 32 || &lines < 10
    Close()
    return
  endif
  var rows = prompt.Plan(prompt.sample, prompt.kind, [getcmdline()])
  if empty(rows)
    Close()
    return
  endif
  var width = min([&columns - 6, 100])
  var lines: list<string> = []
  for row in rows
    var prefix = printf('%d ', row.lnum)
    var limit = width - strlen(prefix) - 2
    add(lines, prefix .. '- ' .. Snippet(row.before, row.col, limit))
    add(lines, prefix .. '+ ' .. Snippet(row.after, row.col, limit))
  endfor
  if popup == 0
    popup = popup_create(lines, {
      pos: 'botleft', line: &lines - &cmdheight - 1, col: (&columns - width) / 2,
      wrap: false, border: [], padding: [0, 1, 0, 1], mapping: false,
      minwidth: width, maxwidth: width, scrollbar: false, zindex: 150,
      title: printf(' %s · %d selected ', prompt.kind, len(prompt.items)),
    })
    setwinvar(popup, 'simplemulti_preview', true)
    matchadd('DiffDelete', '^\d\+ - .*', 10, -1, {window: popup})
    matchadd('DiffAdd', '^\d\+ + .*', 10, -1, {window: popup})
  else
    popup_settext(popup, lines)
  endif
enddef

export def Update()
  var was_open = popup > 0
  try
    Draw()
  catch
    # A missing highlight group or a closed popup must not break input().
    Close()
  endtry
  # input() redraws the command line alone. A populated, "visible" popup
  # can otherwise remain absent from the terminal until input() returns.
  if was_open || popup > 0
    redraw
  endif
enddef

export def Prompt(kind: string, state: dict<any>, items: list<dict<any>>, Plan: func): string
  var label = $'SimpleMulti {kind}: '
  var configured: any = get(g:, 'simplemulti_preview_lines', 4)
  var limit = min([(&lines - &cmdheight - 4) / 2, 12,
    type(configured) == v:t_number ? configured : 4])
  if !has('popupwin') || limit < 1 || !empty(prompt)
    return input(label)
  endif
  # Bound work per keystroke to a sample of entire source lines.
  var sample: list<dict<any>> = []
  var lnum = 0
  for item in sort(copy(items), (a, b) => a.lnum == b.lnum ? a.col - b.col : a.lnum - b.lnum)
    if item.lnum != lnum
      if limit == 0
        break
      endif
      limit -= 1
      lnum = item.lnum
    endif
    add(sample, item)
  endfor
  prompt = {buf: bufnr(), win: win_getid(), tick: b:changedtick,
    state: state, kind: kind, items: items, sample: sample, Plan: Plan}
  var answer = ""
  try
    augroup SimpleMultiPreview
      autocmd!
      autocmd CmdlineChanged * simplemulti#preview#Update()
    augroup END
    answer = input(label)
  finally
    autocmd! SimpleMultiPreview
    prompt = {}
    Close()
  endtry
  return answer
enddef
