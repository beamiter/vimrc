#!/usr/bin/env python3
"""Exercise real no-button SGR motion, clicks and drags in ordinary Vim."""

import unittest
from contextlib import contextmanager

import terminal_drag


# Use the PTY fixture's existing sample timer and atomic result path. Track
# the original window separately so a hover in a split cannot steal focus.
WATCH = r"""
set tabstop=8
let g:jvide_color_hover_delay = 80
let g:loads = get(g:, 'loads', 0) + 1
autocmd VimEnter * let g:source = win_getid()
function! Watch(timer) abort
  let g:samples += 1
  let cards = filter(popup_list(), {_, id -> getwinvar(id, 'jvide_color_hover', 0)})
  let card = get(cards, 0, 0)
  let picker = get(filter(popup_list(), {_, id -> getwinvar(id, 'jvide_color_picker', 0)}), 0, 0)
  let mouse = getmousepos()
  let s = {'seq': g:samples, 'mode': mode(1), 'win': win_getid(), 'source': g:source,
        \ 'cursor': getcurpos()[1:2], 'tick': b:changedtick, 'error': v:errmsg, 'modified': &modified,
        \ 'mouse': [mouse.screenrow, mouse.screencol], 'yank': getreg('z'), 'panes': winnr('$'),
        \ 'supported': exists('##KeyInputPre') && has('balloon_eval_term'),
        \ 'motion': &balloonevalterm, 'expr': &balloonexpr, 'loads': g:loads,
        \ 'clicks': get(g:, 'clicks', 0),
        \ 'left': getwininfo(g:source)[0].leftcol, 'fold': foldclosed(2),
        \ 'card': card, 'body': card ? getbufline(winbufnr(card), 1, '$') : [],
        \ 'picker': picker ? getbufline(winbufnr(picker), 1, '$') : [],
        \ 'popups': len(popup_list()), 'pos': []}
  for n in [2, 3, 4]
    let text = get(getbufline(winbufnr(g:source), n), 0, '')
    let byte = match(text, '#\|0x\|rgb(') + 4
    let pos = screenpos(g:source, n, byte)
    call add(s.pos, [pos.row, pos.col, byte])
  endfor
  call writefile([json_encode(s)], 'state.tmp')
  call rename('state.tmp', 'state.json')
endfunction
"""
COLORS = ["palette", "#fbbf24", "#12345680", "rgb(167, 139, 250)", "plain"]


class Colors(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()

    @contextmanager
    def editor(self, local="", lines=COLORS, motion=True):
        with self.pty.editor("anvil-kitty", WATCH + local, lines=lines) as initial:
            if not initial["supported"]:
                self.skipTest("Vim lacks KeyInputPre or terminal motion")
            yield self.pty.wait(lambda s: s["motion"]) if motion else self.quiet()

    def move(self, row, col):
        self.pty.send(f"\x1b[<35;{col};{row}M")

    def hover(self, pos, value):
        row, col, _ = pos
        self.move(row, col)
        state = self.pty.wait(lambda s: s["body"] and value in s["body"][0])
        self.assertEqual(state["popups"], 1)
        return state

    def click(self, pos):
        row, col, _ = pos
        self.pty.mouse("down", row, col)
        self.pty.pump(.06)
        self.pty.mouse("up", row, col)

    def quiet(self):
        # Allow the real dwell timer to expire, even on a slow machine.
        start = self.pty.wait(lambda _: True)
        return self.pty.wait(lambda s: s["seq"] >= start["seq"] + 7)

    def test_motion_follows_visible_chips(self):
        lines = ["palette", ""] + ["plain"] * 56
        with self.editor(lines=lines, motion=False) as initial:
            self.assertFalse(initial["motion"])
            self.pty.send("2Gi0x38bdf8")
            self.pty.wait(lambda s: s["mode"] == "i" and s["modified"])
            self.assertFalse(self.quiet()["motion"])
            self.pty.send("\x1b")
            for hide, restore in [("G", "gg"), ("2G0D", "u"),
                                  (":JVideColorToggle\r", ":JVideColorToggle\r")]:
                visible = self.pty.wait(lambda s: s["motion"] and s["mode"] == "n")
                self.hover(visible["pos"][0], "#38bdf8")
                self.pty.send(hide)
                hidden = self.pty.wait(lambda s: not s["motion"] and s["mode"] == "n")
                self.assertFalse(hidden["popups"])
                self.pty.send(restore)
            visible = self.pty.wait(lambda s: s["motion"] and s["mode"] == "n")
            self.hover(visible["pos"][0], "#38bdf8")

    def test_adjacent_colors_keep_cursor_and_switch_after_hover(self):
        with self.editor() as state:
            yellow, alpha, purple = state["pos"]
            card = self.hover(yellow, "#fbbf24")
            self.move(yellow[0], yellow[1] + 1)
            stable = self.quiet()
            self.assertEqual(stable["mouse"], [yellow[0], yellow[1] + 1])
            self.assertEqual(stable["card"], card["card"])
            self.assertIn("白底", self.hover(alpha, "#12345680")["body"][1])
            other = self.hover(purple, "#a78bfa")
            self.assertIn(COLORS[3], " ".join(other["body"]))
            for key in ("win", "cursor", "modified", "tick"):
                self.assertEqual(other[key], state[key])
            self.move(purple[0] + 1, purple[1])
            self.assertFalse(self.quiet()["popups"])
            self.move(*yellow[:2])
            self.pty.send("i")
            self.pty.wait(lambda s: s["mode"] == "i")
            self.assertFalse(self.quiet()["popups"])
            self.pty.send("\x1b")
            self.pty.wait(lambda s: s["mode"] == "n" and s["motion"])
            self.hover(yellow, "#fbbf24")
            self.pty.send("j")
            self.pty.wait(lambda s: not s["popups"] and s["cursor"][0] == 2)

    def test_hover_in_inactive_split_and_click_to_focus(self):
        with self.editor():
            self.pty.send(":vsplit\r")
            state = self.pty.wait(lambda s: s["panes"] == 2 and s["win"] != s["source"])
            yellow, alpha, purple = state["pos"]
            # The tooltip spans this narrow split. The next motion can
            # land inside its rectangle, directly above another literal.
            for pos, color in [(yellow, "#fbbf24"), (alpha, "#12345680"), (purple, "#a78bfa")]:
                self.assertEqual(state["win"], self.hover(pos, color)["win"])
            self.click(purple)
            picked = self.pty.wait(lambda s: s["picker"])
            self.assertEqual(picked["win"], state["source"])
            self.assertEqual(picked["cursor"], [4, purple[2]])
            self.assertIn("#a78bfa", picked["picker"][1])
            self.assertEqual(picked["popups"], 1)
            self.pty.send("\x1b")
            self.assertFalse(self.pty.wait(lambda s: not s["popups"])["modified"])

    def test_tab_cjk_and_horizontal_scroll(self):
        prefix = "x" * 106 + "\t中文 "
        with self.editor(lines=["palette", prefix + "0x38bdf8", "#fff", "plain"]):
            self.pty.send(":setlocal nowrap\r2G$")
            state = self.pty.wait(lambda s: s["left"] > 0 and s["pos"][0][0] > 0 and s["motion"])
            target = state["pos"][0]
            self.hover(target, "#38bdf8")
            self.click(target)
            picked = self.pty.wait(lambda s: s["picker"])
            self.assertEqual(picked["cursor"], [2, len(prefix.encode()) + 4])
            self.assertIn("#38bdf8", picked["picker"][1])

    def test_closed_fold_and_drag_do_not_activate_picker(self):
        with self.editor():
            self.pty.send(":setlocal foldmethod=manual foldenable\r:2,3fold\r")
            state = self.pty.wait(lambda s: s["fold"] == 2)
            row, col, _ = state["pos"][0]
            self.move(row, col)
            self.assertFalse(self.quiet()["popups"])
            self.pty.send("zR")
            state = self.pty.wait(lambda s: s["fold"] < 0 and s["motion"])
            row, col, _ = state["pos"][0]
            self.hover([row, col - 3, 1], "#fbbf24")
            self.pty.mouse("down", row, col - 3)
            self.pty.mouse("drag", row, col)
            active = self.pty.wait(lambda s: s["mode"] == "v")
            self.assertTrue(active["motion"])
            self.pty.mouse("drag", row, col + 3)
            self.pty.wait(lambda s: s["cursor"][1] == 7)
            self.pty.mouse("up", row, col + 3)
            self.pty.send('"zy')
            selected = self.pty.wait(lambda s: s["mode"] == "n" and s["yank"] == COLORS[1])
            self.assertFalse(selected["popups"])
            self.assertFalse(selected["modified"])

    def test_switches_and_user_mapping(self):
        for local in ("let g:jvide_color_hover = 0", "set noballoonevalterm", "nnoremap <MouseMove> <Nop>"):
            with self.subTest(local=local), self.editor(local, motion=False) as state:
                self.assertFalse(state["motion"])
                self.click(state["pos"][0])
                self.pty.wait(lambda s: s["picker"])
        for local, expected in [("let g:jvide_color_click = 0", 0),
                                ("nnoremap <LeftMouse> <Cmd>let g:clicks = 1<CR><LeftMouse>", 1)]:
            with self.subTest(local=local), self.editor(local) as state:
                target = state["pos"][0]
                card = self.hover(target, "#fbbf24")
                self.assertIn(":JVideColor", card["body"][-1])
                self.click(target)
                state = self.quiet()
                self.assertEqual(state["clicks"], expected)
                self.assertEqual(state["cursor"], [2, target[2]])
                self.assertFalse(state["popups"])

    def test_reload_and_explicit_motion_opt_out(self):
        with self.editor() as state:
            self.hover(state["pos"][0], "#fbbf24")
            self.pty.send(":JVideReload\r")
            state = self.pty.wait(lambda s: s["loads"] == 2 and s["mode"] == "n" and s["motion"])
            self.assertFalse(state["popups"])
            self.hover(state["pos"][1], "#12345680")
            self.pty.send(":set noballoonevalterm\r")
            state = self.quiet()
            self.assertFalse(state["motion"])
            self.assertFalse(state["popups"])
            self.pty.send(":JVideReload\r")
            self.pty.wait(lambda s: s["loads"] == 3 and s["mode"] == "n")
            state = self.quiet()
            self.assertFalse(state["motion"])
            # Clicking a chip must not depend on motion reporting.
            self.click(state["pos"][0])
            self.pty.wait(lambda s: s["picker"])

    def test_personal_balloon_expression(self):
        with self.editor():
            self.pty.send(":set balloonexpr=42\r")
            self.pty.wait(lambda s: s["expr"] == "42" and s["mode"] == "n")
            self.assertFalse(self.quiet()["motion"])
            self.pty.send(":set balloonexpr=\r")
            state = self.pty.wait(lambda s: not s["expr"] and s["motion"])
            self.hover(state["pos"][2], "#a78bfa")
        with self.editor("set balloonevalterm balloonexpr=42") as state:
            self.move(*state["pos"][0][:2])
            state = self.quiet()
            self.assertFalse(state["card"])
            self.pty.send(":JVideColorToggle\r")
            state = self.quiet()
            self.assertEqual(state["expr"], "42")
            self.assertTrue(state["motion"])


if __name__ == "__main__":
    unittest.main()
