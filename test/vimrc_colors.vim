vim9script

import '../config/core/color_text.vim' as Color

set nomore hidden

def Parse(value: string, order: string = 'argb'): list<number>
  var found = Color.Scan(value, order)
  assert_equal(1, len(found), value)
  return empty(found) ? [] : found[0].rgba
enddef

assert_equal([18, 52, 171, 255], Parse('0X1234aB'))
assert_equal([18, 52, 171, 128], Parse('0x801234ab'))
assert_equal([18, 52, 171, 128], Parse('0x1234ab80', 'rgba'))
assert_equal([0, 204, 255, 255], Parse('#0Cf'))
assert_equal([170, 51, 204, 68], Parse('#A3C4'))
assert_equal([170, 51, 204, 68], Parse('#aa33CC44'))
assert_equal([255, 0, 128, 128], Parse('RGB(100% 0% 50% / 50%)'))
assert_equal([15, 32, 0, 64], Parse('rgba( 15,32, 0, .25 )'))
assert_equal([0, 255, 255, 255], Parse('hsl(.5turn 100% 50%)'))
assert_equal([255, 0, 255, 0], Parse('hsla(-60deg, 100%, 50%, 0)'))
assert_equal([128, 128, 128, 255], Parse('hsl(400grad, 0%, 50%)'))
assert_equal([128, 0, 127], Color.Blend([255, 0, 0, 128], [0, 0, 255]))
assert_equal([0, 0, 0], Color.Blend([255, 0, 0, 0], [0, 0, 0]))
assert_equal('#ABC', Color.Format([170, 187, 204, 255], '#', '#DEF'))
assert_equal('#aabbcd', Color.Format([170, 187, 205, 255], '#', '#abc'))
assert_equal('0XFF1234AB', Color.Format([18, 52, 171, 255], '0x', '0XAABBCCDD'))
assert_equal('0x1234ab80', Color.Format([18, 52, 171, 128], '0x', '', 'rgba'))
assert_equal('rgb(255 0 0 / 1)', Color.Format([255, 0, 0, 255], 'rgb', 'rgb(0 0 0 / 1)'))
for value in ['#ff', '#ffaa0', '#1234567', '#123456789', '0xabc', '0x1234567', '0xffffff123',
    'var0x123456', '#abcdefg', '#abcdef_more', '0xabceffU', '##fff', 'xrgb(1,2,3)',
    'rgb(0, ,3)', 'rgb(1, 2 3)', 'rgb(0 0 1 2)', 'rgb(0 0 0 /)', 'rgb(-1 0 0)', 'rgb(256 0 2)',
    'rgb(1e3,0,2)', 'rgb(1,2,3/0)', 'rgb(1 2 3 / 2)', 'hsl(180 75 50)', 'hsl(0x 0% 0%)']
  assert_equal([], Color.Scan(value), value)
endfor
for i in range(256)
  var rgba = [i, (i * 97) % 256, 255 - i, (i * 233) % 256]
  for kind in ['#', '0x', 'rgb', 'hsl']
    var text = Color.Format(rgba, kind)
    assert_equal(rgba, Parse(text), text)
  endfor
endfor

def Chips(n: number, buf: number = bufnr()): list<dict<any>>
  return filter(prop_list(n, {bufnr: buf}), (_, prop) => get(prop, 'type', '') =~# '^JVideColorChip')
enddef

def Style(n: number, index: number = 0): dict<any>
  return hlget(Chips(n)[index].type)[0]
enddef

def Panel(): list<string>
  var ids = filter(popup_list(), (_, id) => getwinvar(id, 'jvide_color_picker', false))
  return empty(ids) ? [] : getbufline(winbufnr(ids[0]), 1, '$')
enddef

const FILE = tempname()
const PREFIX = '颜色 🎨 = '
const SOURCE = [PREFIX .. '0X1234AB, #fff', 'overlay = #ff000080', 'rgb(40 80 100 / 50%)', 'x']
writefile(SOURCE, FILE)
execute 'edit ' .. fnameescape(FILE)
const BUF = bufnr()
cursor(1, strlen(PREFIX) + 4)
const ORIGIN = [line('.'), col('.'), b:changedtick, undotree().seq_cur]
prop_type_add('JVideForeign', {highlight: 'Comment', override: true})
prop_add(1, 1, {length: 3, type: 'JVideForeign'})
@/ = 'search stays'
setreg('"', 'register stays')
highlight Normal guibg=#000000
redraw!
JVideColorRefresh
assert_equal([[strlen(PREFIX) + 1, 8], [strlen(PREFIX) + 11, 4]],
  mapnew(Chips(1), (_, p) => [p.col, p.length]))
assert_equal('#1234ab', Style(1).guibg)
assert_equal('#ffffff', Style(1).guifg)
assert_equal('#000000', Style(1, 1).guifg)
assert_equal('#800000', Style(2).guibg)
highlight Normal guibg=#ffffff
doautocmd <nomodeline> ColorScheme
assert_equal('#ff7f7f', Style(2).guibg)
const CHIP = prop_type_get(Chips(1)[0].type)
assert_equal([25, false, false], [CHIP.priority, !!CHIP.combine, &modified])
# Some Vim 9.1 builds accept override but omit it from prop_type_get().
# Probe an independent type so a missing override on a chip still fails.
if has_key(prop_type_get('JVideForeign'), 'override')
  assert_true(CHIP.override)
endif
assert_equal('<Cmd>JVideColor<CR>', maparg(' co', 'n'))
assert_equal('<Cmd>JVideColorToggle<CR>', maparg(' cO', 'n'))
feedkeys(' co', 'xt')
assert_match('AARRGGBB', Panel()[0])
feedkeys('LjljhjH', 'xt')
assert_equal(Color.Hex(Color.Blend([34, 53, 170, 239], Color.Background())), Style(1).guibg, 'trial')
assert_equal(SOURCE, getline(1, '$'))
feedkeys("\<Esc>", 'xt')
assert_equal('#1234ab', Style(1).guibg)
assert_equal(ORIGIN, [line('.'), col('.'), b:changedtick, undotree().seq_cur])
assert_equal('search stays', @/)
assert_equal('register stays', getreg('"'))
feedkeys(" coLr\<CR>", 'xt')
assert_equal(ORIGIN, [line('.'), col('.'), b:changedtick, undotree().seq_cur])
feedkeys(" col\<CR>", 'xt')
assert_equal(PREFIX .. '0X1334AB, #fff', getline(1))
assert_equal('#1334ab', Style(1).guibg)
undo
assert_equal(SOURCE, getline(1, '$'))
assert_false(&modified)
cursor(1, strlen(PREFIX) + 1)
feedkeys(" cofy\<CR>", 'xt')
assert_equal('rgb(18, 52, 171)', getreg('"'))
assert_equal(PREFIX .. 'rgb(18, 52, 171), #fff', getline(1))
undo

# Stale or read-only targets must not be rewritten by the filter.
cursor(1, strlen(PREFIX) + 1)
JVideColor
setline(2, '#ffeecc')
feedkeys("l\<CR>", 'xt')
assert_equal(SOURCE[0], getline(1))
assert_equal('#ffeecc', getline(2))
setlocal readonly
feedkeys(" col\<CR>", 'xt')
assert_equal(SOURCE[0], getline(1))
setlocal noreadonly
JVideColorToggle
assert_equal([], Chips(1))
assert_equal('JVideForeign', prop_list(1)[0].type)
undo
doautocmd <nomodeline> TextChanged
sleep 80m
assert_equal([], Chips(1))
JVideColorToggle
assert_equal(2, len(Chips(1)))
b:jvide_color_preview = false
JVideColorRefresh
assert_equal([], Chips(1))
unlet b:jvide_color_preview

# Repeated views of one source must not accumulate properties.
split
redraw!
JVideColorRefresh
assert_equal(2, len(Chips(1)))
enew
setline(1, ['0x80204060', repeat(' ', 8192) .. '#000', '#abc'] + repeat(['test'], 120) + ['#dadaff'])
setlocal nowrap foldmethod=manual foldenable
:3,123fold
cursor(1, 1)
redraw!
JVideColorRefresh
assert_equal(2, len(Chips(1, BUF)))
assert_equal([], Chips(2))
assert_equal([], Chips(3))
assert_equal('#dadaff', Style(124).guibg)
const OTHER = bufnr()
wincmd p
JVideColorRefresh
assert_equal(1, len(Chips(124, OTHER)))
wincmd p
g:jvide_color_0x_order = 'rgba'
JVideColorRefresh
assert_equal('#802040', Color.Hex(Parse('0x80204060', 'rgba')))
assert_equal(Color.Hex(Color.Blend([128, 32, 64, 96], Color.Background())), Style(1).guibg)
b:vimrc_large_file = 1
JVideColorRefresh
assert_equal([], Chips(1))
b:vimrc_large_file = 0
setlocal binary
JVideColorRefresh
assert_equal([], Chips(1))
setlocal nobinary
unlet g:jvide_color_0x_order
only
setline(1, join(mapnew(range(300), (_, i) => printf('#%06x', i))))
redraw!
JVideColorRefresh
assert_true(len(Chips(1)) <= 256 && len(Chips(1)) >= 250)
assert_true(len(filter(prop_type_list(), (_, name) => name =~# '^JVideColorChip')) <= 256)
setline(1, '0xabcdef')
redraw!
JVideColorRefresh
cursor(1, 3)
JVideColor
nnoremap <leader>co <Cmd>echo 'mine'<CR>
execute 'source ' .. fnameescape(g:jvide_root .. '/.vimrc')
assert_equal([], Panel())
assert_match('mine', maparg(' co', 'n'))
JVideColorRefresh
assert_equal('#abcdef', Style(1).guibg)
delete(FILE)
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
