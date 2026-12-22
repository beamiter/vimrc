vim9script

set nocompatible nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
execute 'source ' .. fnameescape(ROOT .. '/plugin/simpleterminal.vim')

def TestSpec(_argument: string): dict<any>
  return {
    command: ['sh', '-c', 'for i in 1 2; do echo sample.c:7:2:problem; echo sample.c:7:5:problem; echo sample.c:7:2:other; done; sleep 3'],
    cwd: '/tmp',
    name: 'test-shell',
    remote: false,
  }
enddef
g:SimpleTerminalSpecProvider = TestSpec

simpleterminal#New('')
var state = simpleterminal#State()
assert_equal(1, len(state.sessions))
assert_equal('test-shell', state.sessions[0].name)
assert_true(state.popup > 0)
var previous = getcwd()
execute 'lcd ' .. fnameescape(ROOT .. '/tests')
var saved = getcwd()
var popups = popup_list()
var efm = &errorformat
&errorformat = '%f:%l:%c:%m'
term_wait(state.sessions[0].bufnr, 150)
g:result_events = 0
autocmd User SimpleResultsChanged g:result_events += 1
autocmd User SimpleResultsChanged throw 'broken result observer'
setqflist([], ' ', {title: 'past', items: []})
setqflist([], ' ', {title: 'newest', items: []})
silent colder
try
  SimpleTerminalQuickfix
catch
  assert_report('observer escaped quickfix export: ' .. v:exception)
endtry
assert_equal(1, g:result_events)
assert_equal('newest', getqflist({nr: 2, title: 0}).title)
assert_equal(saved, getcwd())
var qf = getqflist()
assert_equal([2, 5, 2], mapnew(qf, (_, item) => item.col))
assert_equal(['problem', 'problem', 'other'], mapnew(qf, (_, item) => item.text))
if !empty(qf)
  assert_equal('/tmp/sample.c', fnamemodify(bufname(qf[0].bufnr), ':p'))
  assert_equal([7, 2, 'problem'], [qf[0].lnum, qf[0].col, qf[0].text])
endif
var qid = getqflist({id: 0}).id
assert_equal(state.sessions[0].bufnr, getqflist({context: 0}).context.simpleterminal)
SimpleTerminalQuickfix
assert_equal(qid, getqflist({id: 0}).id)
setloclist(0, [], ' ', {title: 'prior', items: []})
setloclist(0, [], ' ', {title: 'latest', items: []})
silent lolder
SimpleTerminalQuickfix!
assert_equal(qf, getloclist(0))
assert_equal(qid, getqflist({id: 0}).id)
assert_equal(saved, getcwd())
var lid = getloclist(0, {id: 0}).id
SimpleTerminalQuickfix!
assert_equal(lid, getloclist(0, {id: 0}).id)
assert_equal(2, g:result_events, 'unchanged output does not consume history or redraw')
&errorformat = '%f@%l@%m'
SimpleTerminalQuickfix
SimpleTerminalQuickfix!
assert_equal(qf, getqflist())
assert_equal(lid, getloclist(0, {id: 0}).id)
&errorformat = '%f:%l:%z'
SimpleTerminalQuickfix!
assert_equal(saved, getcwd())
assert_equal(lid, getloclist(0, {id: 0}).id)
silent lolder
assert_equal('latest', getloclist(0, {title: 0}).title)
silent lolder
assert_equal('prior', getloclist(0, {title: 0}).title)
assert_equal(2, g:result_events, 'only successful exports notify listeners')
&errorformat = efm
assert_equal(popups, popup_list())
silent lcd -
assert_equal(previous, getcwd(), 'terminal output must preserve directory history')
simpleterminal#Hide()
assert_equal(0, simpleterminal#State().popup)
simpleterminal#Show()
assert_true(simpleterminal#State().popup > 0)
simpleterminal#Kill()
assert_equal(0, len(simpleterminal#State().sessions))

assert_equal(2, exists(':SimpleTerminalToggle'))
assert_match('simpleterminal', maparg('<Plug>(simpleterminal-toggle)', 'n'))
if !empty(v:errors)
  writefile(v:errors, ROOT .. '/tests/errors.log')
  cquit
endif
qa!
