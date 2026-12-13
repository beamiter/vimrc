vim9script

set nocompatible nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
execute 'source ' .. fnameescape(ROOT .. '/plugin/simpleterminal.vim')

def TestSpec(_argument: string): dict<any>
  return {
    command: ['sh', '-c', 'echo sample.c:7:2:problem; sleep 3'],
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
var saved = getcwd()
var efm = &errorformat
&errorformat = '%f:%l:%c:%m'
term_wait(state.sessions[0].bufnr, 150)
SimpleTerminalQuickfix
assert_equal(saved, getcwd())
var qf = getqflist()
assert_equal(1, len(qf))
if !empty(qf)
  assert_equal('/tmp/sample.c', fnamemodify(bufname(qf[0].bufnr), ':p'))
  assert_equal([7, 2, 'problem'], [qf[0].lnum, qf[0].col, qf[0].text])
endif
&errorformat = '%f@%l@%m'
SimpleTerminalQuickfix
assert_equal(qf, getqflist())
&errorformat = efm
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
