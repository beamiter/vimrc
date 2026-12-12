vim9script

import './keyboard.vim' as keyboard

set nomore
keyboard.Check('rename_preview', 'VIMRC_TEST_RENAME', [
  ['', '^python n 2 idle'],
  [' lN', '^python n 2 active'],
  ["新名\<CR>", '^vimrcrename n 4 active'],
  ['d', '^vimrcdiskdiff n .*新名()'],
  [']f', '^vimrcdiskdiff n .*新名() + 新名()'],
  ['q', '^vimrcrename n 5 active'],
  ['a', '^vimrcrename n 3 active.*确认整批'],
  ["\<CR>", '^python n .*idle .*新名()'],
  [' sc', '^vimrcchanges n .*重命名结果.*1/2'],
  ['jx', '^vimrcchanges n 5 .*0/2'],
  ['A', '^vimrcchanges n 5 .*1/2'],
  ['q', '^python n .*idle .*新名()'],
  [' su', '^python n .*idle .* name()'],
])
