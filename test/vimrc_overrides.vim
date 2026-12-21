vim9script

set nomore

assert_equal(';', g:mapleader)
assert_equal('<Cmd>VimrcSave<CR>', maparg(';fs', 'n'))
assert_equal('', maparg('<Space>fs', 'n'))
assert_equal(0, get(g:, 'simpleeditorconfig_enable', -1))
assert_equal('before-loaded', get(g:, 'vimrc_before_test', ''))
assert_equal('after-loaded', get(g:, 'vimrc_after_test', ''))
assert_equal(g:vimrc_root, get(g:, 'vimrc_before_root', ''))
assert_match('/.vimrc.before$', g:vimrc_context.local_before)
assert_match('/.vimrc.local$', g:vimrc_context.local_after)

# Compiled registry helpers must use the configured leader on both loads.
assert_equal('<Cmd>VimrcCompareSelect<CR>', maparg(';fM', 'n'))
assert_equal('', maparg('<Space>fM', 'n'))
nnoremap ;fM <Cmd>echo 'personal'<CR>
nunmap ;fV
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
assert_equal("<Cmd>echo 'personal'<CR>", maparg(';fM', 'n'))
assert_equal('<Cmd>VimrcCompare<CR>', maparg(';fV', 'n'))

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
