#!/usr/bin/env python3
"""Check native guide geometry and cursor styling through real Vim PTYs and jterm_core."""

import unittest

from terminal_bridge import HOSTS, bridge

SOURCE = """def outer():
    if cond:
        界 = 1

        return 2
    if again:
\t\treturn 3
    return 0
"""


def strokes(window):
    """Express frame columns relative to the split's text origin, after scrolling."""
    origin = window["view"]["column"] + window["textoff"]
    return sorted((g["row"], g["rows"], g["column"] - origin, g["active"])
                  for g in window.get("indent_guides", []))


class NativeFocus(unittest.TestCase):
    def start(self, host=HOSTS[0], protocol=9, before=""):
        self.fixture = bridge.VimrcWorkbenchTests()
        self.fixture.setUp()
        self.addCleanup(self.fixture.tearDown)
        (self.fixture.home / ".vimrc.before").write_text(before, encoding="utf-8")
        (self.fixture.root / "scope.py").write_text(SOURCE, encoding="utf-8")
        self.editor = self.fixture.editor(authenticate=False, extra_env={"TERM_PROGRAM": host})
        self.editor.send({"action": "auth", "token": self.editor.token,
                          "protocol": 1, "render_protocol": protocol})
        self.editor.wait(lambda m: m.get("event") == "state")
        self.editor.ex("edit scope.py | setlocal ft=python sw=4 ts=4 | call cursor(3,9)")
        return self.editor

    def frame(self):
        frame = self.editor.gui_frame()
        self.assertTrue(frame["supported"], frame.get("fallback_reason"))
        return frame

    def test_source_pointer_and_scope(self):
        for host in HOSTS:
            with self.subTest(host=host):
                editor = self.start(host)
                initial = self.frame()
                window = initial["windows"][0]
                self.assertTrue(window["native_pointer"] and window["native_scroll"])
                # The empty line inside the first block joins its two halves.
                self.assertEqual([(1, 7, 0, False), (2, 3, 4, True), (6, 1, 4, False)], strokes(window))
                self.assertEqual((8, 2), (initial["cursor"]["byte_column"], initial["cursor"]["width"]))
                source = {key: window[key] for key in ("window", "buffer", "changedtick")}
                # The second block uses tabs. Two bytes still span eight cells.
                for phase in ("press", "release"):
                    editor.request("pointer", phase=phase, gesture=1, line=7, byte_column=2, **source)
                moved = self.frame()
                self.assertEqual((7, 2), (moved["cursor"]["line"], moved["cursor"]["byte_column"]))
                self.assertEqual([(1, 7, 0, False), (2, 3, 4, False), (6, 1, 4, True)],
                                 strokes(moved["windows"][0]))
                editor.keys("j")
                editor.state_where(lambda s: s.get("line") == 8)
                self.assertEqual([(1, 7, 0, True), (2, 3, 4, False), (6, 1, 4, False)],
                                 strokes(self.frame()["windows"][0]))
                self.assertEqual([SOURCE.splitlines(), 0, source["changedtick"]],
                                 self.fixture.capture(editor, "[getline(1,'$'), &modified, b:changedtick]"))
                self.doCleanups()

    def test_splits_and_horizontal_scroll(self):
        editor = self.start()
        old = self.frame()["window"]
        editor.ex("vsplit | call cursor(7,3) | setlocal nowrap sidescrolloff=0 | call winrestview({'leftcol':3})")
        frame = self.frame()
        windows = {w["window"]: w for w in frame["windows"]}
        current = windows[frame["window"]]
        self.assertEqual(3, current["leftcol"])
        self.assertEqual([(2, 3, 1, False), (6, 1, 1, True)], strokes(current))
        self.assertEqual([(1, 7, 0, False), (2, 3, 4, False), (6, 1, 4, False)], strokes(windows[old]))
        editor.ex("wincmd p")
        returned = self.frame()
        self.assertEqual(old, returned["window"])
        self.assertEqual([(old, 2)], [(w["window"], g["row"]) for w in returned["windows"]
                                     for g in w["indent_guides"] if g["active"]])

    def test_native_scroll_overscan(self):
        editor = self.start()
        editor.ex("call append('$', repeat(['# tail'], 30)) | setlocal scrolloff=0 | call cursor(5,9)")
        before = self.frame()["windows"][0]
        source = {k: before[k] for k in ("window", "buffer", "changedtick", "leftcol", "topline", "skipcol")}
        editor.request("scroll_view", lines=3, **source)
        after = self.frame()["windows"][0]
        self.assertEqual(4, after["topline"])
        # Both stroke starts now lie in the retained rows above the viewport.
        self.assertEqual([(-2, 7, 0, False), (-1, 3, 4, True), (3, 1, 4, False)], strokes(after))

    def test_scroll_drag_then_commit_chinese(self):
        for host in HOSTS:
            with self.subTest(host=host):
                editor = self.start(host)
                editor.ex("call append('$', repeat(['界a中b'], 80)) | setlocal scrolloff=0 | normal! 20Gzt")
                view = self.frame()["windows"][0]
                source = {k: view[k] for k in ("window", "buffer", "changedtick")}
                for step in (2, 1, -1):
                    request = editor.request("scroll_view", lines=step, **source,
                                             **{k: view[k] for k in ("leftcol", "topline", "skipcol")})
                    after = self.frame()["windows"][0]
                    self.assertEqual((request["id"], view["topline"] + step),
                                     (after["scroll_ack"], after["topline"]))
                    view = after

                # The second wide character starts after four bytes, three cells.
                # The drag still belongs to the source that Vim acknowledged.
                for phase, line, byte in (("press", 24, 4), ("drag", 25, 0), ("release", 25, 0)):
                    editor.request("pointer", phase=phase, gesture=1, line=line, byte_column=byte, **source)
                drag = self.frame()
                self.assertEqual(("v", 25, 2), (drag["mode"], drag["cursor"]["line"], drag["cursor"]["width"]))
                editor.keys("y")
                editor.state_where(lambda s: s["mode"] == "n")
                self.assertEqual(["中b", "界"], self.fixture.capture(editor, "getreg('\"', 1, 1)"))
                editor.keys("i你好")
                editor.state_where(lambda s: s["mode"] == "i" and s["column"] == 11)
                committed = self.frame()
                cursor = committed["cursor"]
                self.assertEqual((24, 10, "vertical"),
                                 (cursor["line"], cursor["byte_column"], cursor["appearance"]["shape"]))
                self.assertEqual(view["view"]["column"] + view["textoff"] + 7, cursor["column"])
                editor.keys("\x1b")
                editor.state_where(lambda s: s["mode"] == "n")
                self.assertEqual("界a你好中b", self.fixture.capture(editor, "getline(24)"))
                editor.keys("u")
                editor.state_where(lambda s: s["changedtick"] > committed["changedtick"])
                self.assertEqual("界a中b", self.fixture.capture(editor, "getline(24)"))
                self.doCleanups()

    def test_wrap_and_fold_ownership(self):
        editor = self.start()
        editor.ex("call setline(3, repeat(' ',8) .. repeat('x',160)) | setlocal wrap | call cursor(5,9)")
        wrapped = self.frame()["windows"][0]
        self.assertTrue(wrapped["native_pointer"])
        self.assertEqual(1, wrapped["wrap_parts"][3])
        self.assertTrue(all(not (row <= 3 < row + size) for row, size, _, _ in strokes(wrapped)))
        self.assertIn((5, 1, 4, True), strokes(wrapped))
        editor.ex("setlocal foldmethod=manual foldenable | 3,5fold | call cursor(7,3)")
        folded = self.frame()["windows"][0]
        self.assertEqual(5, folded["fold_ends"][2])
        self.assertFalse(folded["native_pointer"])
        self.assertEqual([(1, 1, 0, False), (3, 3, 0, False), (4, 1, 4, True)], strokes(folded))

    def test_mode_cursor_and_theme(self):
        editor = self.start()
        editor.ex('execute "source " .. fnameescape(g:vimrc_root .. "/runtime/colors/spacemacs.vim")')
        colors = set()
        for mode, shape in [("n", "block"), ("i", "vertical"), ("R", "horizontal"), ("v", "block")]:
            if mode != "n":
                editor.keys(mode)
                editor.state_where(lambda s: s["mode"] == mode)
            cursor = self.frame()["cursor"]["appearance"]
            self.assertEqual(shape, cursor["shape"])
            self.assertEqual(mode in ("n", "v"), cursor["blinkon"] == 0)
            colors.add(cursor["style"]["background"])
            if mode != "n":
                editor.keys("\x1b")
                editor.state_where(lambda s: s["mode"] == "n")
        self.assertNotIn(None, colors)
        self.assertEqual(4, len(colors))
        editor.ex("hi JVideIndentGuide guifg=#112233 | hi JVideActiveGuide guifg=#113355 | "
                  "hi JVideNormalCursor guibg=#ffcc11")
        custom = self.frame()
        self.assertEqual(0xffcc11, custom["cursor"]["appearance"]["style"]["background"])
        self.assertEqual({(False, 0x112233), (True, 0x113355)},
                         {(g["active"], g["color"]) for g in custom["windows"][0]["indent_guides"]})

    def test_personal_cursor_and_guide_overrides(self):
        editor = self.start(before="set guicursor=n:ver43")
        initial = self.frame()
        self.assertEqual(43, initial["cursor"]["appearance"]["percentage"])
        editor.ex("let b:jvide_indent_guides = 0")
        disabled = self.frame()
        self.assertNotIn("indent_guides", disabled["windows"][0])
        self.assertEqual(initial["runs"], disabled["runs"])
        editor.ex("unlet b:jvide_indent_guides | let b:vimrc_large_file = 1")
        self.assertNotIn("indent_guides", self.frame()["windows"][0])
        editor.ex("unlet b:vimrc_large_file | setlocal filetype=markdown")
        self.assertNotIn("indent_guides", self.frame()["windows"][0])

    def test_native_palette_tracks_theme_and_can_be_disabled(self):
        editor = self.start()
        editor.ex('execute "set runtimepath^=" .. fnameescape(g:vimrc_root .. "/runtime")')
        editor.ex("runtime plugin/spacemacs_theme.vim | SpacemacsThemeDark")
        dark = self.frame()
        self.assertEqual(0x121720, dark["default_style"]["background"])
        editor.ex("SpacemacsThemeToggle")
        light = self.frame()
        self.assertEqual(0xfafbfd, light["default_style"]["background"])
        self.assertNotEqual(dark["cursor"]["appearance"]["style"], light["cursor"]["appearance"]["style"])
        self.assertEqual(strokes(dark["windows"][0]), strokes(light["windows"][0]))
        editor.ex("let g:jvide_native_palette = 0 | SpacemacsThemeDark")
        self.assertEqual(0x292b2e, self.frame()["default_style"]["background"])

    def test_startup_opt_out(self):
        editor = self.start(before="let g:prior = &guicursor\nlet g:jvide_mode_cursor = 0\n"
                                  "let g:jvide_indent_guides = 0")
        self.assertEqual(1, self.fixture.capture(editor, "&guicursor ==# g:prior"))
        self.assertNotIn("indent_guides", self.frame()["windows"][0])
        editor.ex("let b:jvide_indent_guides = 1")
        self.assertTrue(strokes(self.frame()["windows"][0]))

    def test_protocol_8(self):
        self.start(protocol=8)
        window = self.frame()["windows"][0]
        self.assertNotIn("indent_guides", window)
        self.assertTrue(window["native_pointer"])


if __name__ == "__main__":
    unittest.main()
