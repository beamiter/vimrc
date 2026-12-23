#!/usr/bin/env python3
"""Exercise JVide's Vim-owned pickers through authenticated frames and real PTY mouse input."""

import shutil
import time
import unittest

from terminal_bridge import HOSTS, ROOT, bridge, quick_query, source_identity


def mouse(row, column, button=0):
    # SGR uses one-based screen positions. Wheel notches have no release.
    event = f"\x1b[<{button};{column + 1};{row + 1}"
    return event + "M" + (event + "m" if button == 0 else "")


def excerpt(rows):
    return [int(text.partition("│")[0].split()[-1]) for text in rows.values() if "│" in text]


class PickerInput(unittest.TestCase):
    def start(self, host):
        self.fixture = bridge.VimrcWorkbenchTests()
        self.fixture.setUp()
        self.addCleanup(self.fixture.tearDown)
        path = self.fixture.root / "test_pick.py"
        path.write_text("# 中文\n" + "".join(f"def test_row_{n:02}(): pass\n" for n in range(1, 18)))
        self.editor = self.fixture.editor(
            authenticate=False, extra_env={"TERM_PROGRAM": host},
            plugins=(*bridge.PLUGINS, "simplefinder", "simpleline", "simplemulti"),
            extra_setup="set mouse=a ttymouse=sgr mousetime=1000\n")
        self.editor.send({"action": "auth", "token": self.editor.token, "protocol": 1, "render_protocol": 9})
        self.editor.wait(lambda m: m.get("event") == "state")
        self.editor.ex("edit test_pick.py | vsplit")
        self.origin = source_identity(self.editor.snapshot())
        return self.editor

    def card(self, needle):
        deadline = time.monotonic() + 3
        while time.monotonic() < deadline:
            self.editor.pump(0.04)
            frame = self.editor.gui_frame()
            for popup in frame.get("popups", []):
                rows = {}
                for run in popup["runs"]:
                    rows[run["row"]] = rows.get(run["row"], "") + run["text"]
                if any(needle in text for text in rows.values()):
                    self.assertTrue(frame["supported"])
                    self.assertEqual("picker", popup["kind"])
                    self.assertFalse(any(w["native_scroll"] or w["native_pointer"] for w in frame["windows"]))
                    return popup["view"]["column"] + 6, rows
        self.fail(f"Missing {needle!r} in picker, PTY ended with {self.editor.screen[-350:]!r}")

    @unittest.skipUnless(shutil.which("rg"), "project disk search needs ripgrep")
    def test_project_peek(self):
        for host in HOSTS:
            with self.subTest(host=host):
                editor = self.start(host)
                calls = self.fixture.root / "调用.py"
                calls.write_text("订单 = price_for(3)\n")
                # Both calls occur after multibyte text. Neither exists on disk.
                editor.ex("call setline(1, '单价 = price_for(1) + price_for(2)') | call cursor(1, 1)")
                # A syntax property covers both hits. Native renderers must
                # still show both selections and distinguish the primary.
                editor.ex("call prop_type_add('PeekSyntax', {'bufnr':bufnr(), 'priority':11, "
                          "'highlight':'Title', 'override':1}) | "
                          "call prop_add(1, 1, {'type':'PeekSyntax', 'length':strlen(getline(1))})")
                state = editor.snapshot()
                source = source_identity(state)
                self.assertIn("simple_peek_text", state["capabilities"])
                self.fixture.workbench(editor, "simple_peek_text", state=state)
                self.card("项目文本 · 单价")
                editor.keys("\x1b")
                editor.wait(lambda m: m.get("event") in ("render", "render_delta") and m.get("popups") == [])
                quick_query(editor, "!!price_for")
                x, rows = self.card("1/3")
                first = next(y for y, text in rows.items() if "› " in text)
                self.assertIn("test_pick.py:1:6", rows[first])
                self.assertTrue(any("▶" in text and "单价" in text for text in rows.values()))
                body = next(y for y, text in rows.items() if "▶" in text)
                editor.keys(mouse(body, x, 65) * 2)
                # Wait for the newly revealed line. The old frame also has line 3.
                _, shifted = self.card(f"{max(excerpt(rows)) + 2:3d} │")
                self.assertEqual(3, min(excerpt(shifted)))
                self.assertEqual(source, source_identity(editor.snapshot()))
                editor.keys(mouse(first + 1, x))
                _, rows = self.card("2/3")
                self.assertIn("test_pick.py:1:21", rows[first + 1])
                editor.keys(mouse(first + 1, x, 65))
                _, rows = self.card("3/3")
                self.assertTrue(any("▶" in text and "订单" in text for text in rows.values()))
                # Narrow by Unicode path and accept the filtered match. A
                # double click on a preview line must never accept a result.
                editor.keys("调用")
                x, rows = self.card("1/1")
                body = next(y for y, text in rows.items() if "▶" in text)
                editor.keys(mouse(body, x) * 2)
                self.card("1/1")
                self.assertEqual(source, source_identity(editor.snapshot()))
                editor.keys("\r")
                jumped = editor.state_where(lambda s: s["buffer"] != source["buffer"])
                self.assertEqual((1, len("订单 = ".encode()) + 1), (jumped["line"], jumped["column"]))
                self.assertEqual([], editor.gui_frame()["popups"])
                editor.keys("\x0f")
                editor.state_where(lambda s: source_identity(s) == source)
                quick_query(editor, "!!price_for")
                self.card("1/3")
                editor.keys("test_pick\x0e")
                self.card("2/2")
                editor.keys("\x01")
                editor.wait(lambda m: m.get("event") in ("render", "render_delta") and m.get("popups") == [])
                self.assertEqual({"primary": 2, "count": 2, "kind": "ranges"},
                                 self.fixture.capture(editor, "simplemulti#Summary()"))
                selected = [run for run in editor.gui_frame()["runs"]
                            if run["window"] == source["window"] and run["line"] == 1 and run["style"]["reverse"]]
                self.assertEqual([("price_for", False), ("price_for", True)],
                                 [(run["text"], run["style"]["bold"]) for run in selected])
                editor.ex("SimpleMultiReplace price")
                self.assertEqual("单价 = price(1) + price(2)", self.fixture.capture(editor, "getline(1)"))
                editor.keys("u")
                editor.state_where(lambda s: s["changedtick"] > source["changedtick"] + 1)
                self.assertEqual("单价 = price_for(1) + price_for(2)", self.fixture.capture(editor, "getline(1)"))
                self.assertEqual("订单 = price_for(3)\n", calls.read_text())
                self.assertTrue((self.fixture.root / "test_pick.py").read_text().startswith("# 中文\n"))
                self.doCleanups()

    @unittest.skipUnless(shutil.which("rg"), "project disk search needs ripgrep")
    def test_checked_peek_replacement(self):
        for host in HOSTS:
            with self.subTest(host=host):
                editor = self.start(host)
                action = "simple_resume_peek"
                peer = self.fixture.root / "订单.py"
                peer.write_text("金额 = price(3)\n")
                original = "单价 = price(1) + price(2)"
                editor.ex(f"call setline(1, '{original}') | call cursor(1, 1)")
                state = editor.snapshot()
                self.assertNotIn(action, state["capabilities"])
                self.fixture.workbench(editor, action, state=state, ok=False)
                quick_query(editor, "!!price")
                x, rows = self.card("1/3")
                first = next(y for y, text in rows.items() if "› " in text)
                # Checkbox starts at column 2 inside the padded frame.
                editor.keys(mouse(first, x - 3))
                _, selected = self.card("[ ] ›")
                self.assertIn("[ ] › test_pick.py:1:6", selected[first])
                editor.keys("\x1b")
                ready = editor.state_where(lambda s: action in s["capabilities"])
                self.assertEqual(source_identity(state), source_identity(ready))
                self.fixture.workbench(editor, action, state=ready)
                _, resumed = self.card("[ ] ›")
                self.assertIn("[ ] › test_pick.py:1:6", resumed[first])
                editor.keys("\x05小计")
                self.card("单价 = price(1) + 小计(2)")
                self.assertEqual(source_identity(state), source_identity(editor.snapshot()))
                editor.keys("\r")
                editor.state_where(lambda s: s["buffer"] != state["buffer"])
                self.assertIn("2/2 处", self.fixture.capture(editor, "getline(1)"))
                self.assertEqual("金额 = price(3)\n", peer.read_text())
                editor.keys("a")
                editor.state_where(lambda s: s["buffer"] == state["buffer"] and s["changedtick"] > state["changedtick"])
                text = "[getline(1), getbufline('订单.py', 1)[0]]"
                self.assertEqual(["单价 = price(1) + 小计(2)", "金额 = 小计(3)"], self.fixture.capture(editor, text))
                editor.ex("VimrcReplaceUndo")
                self.assertEqual([original, "金额 = price(3)"], self.fixture.capture(editor, text))
                self.assertEqual("金额 = price(3)\n", peer.read_text())
                self.doCleanups()

    def test_file_picker(self):
        for host in HOSTS:
            with self.subTest(host=host):
                editor = self.start(host)
                quick_query(editor, "[test")
                x, rows = self.card("1 / 17")
                first = next(y for y, text in rows.items() if "›" in text)
                preview = next(y for y, text in rows.items() if "▶" in text)
                # Clicks on the excerpt and input outside the rows are inert.
                editor.keys(mouse(first + 1, 2) + mouse(first + 2, x - 5) +
                            mouse(first - 1, x, 65) + mouse(preview, x) * 2)
                self.card("1 / 17")
                editor.keys(mouse(first + 8, x))
                _, rows = self.card("9 / 17")
                self.assertIn("test_row_09", rows[first + 8])
                self.assertTrue(any("▶" in s and "test_row_09" in s for s in rows.values()))
                self.assertEqual(list(range(7, 14)), excerpt(rows))
                editor.keys(mouse(preview, x, 65) * 4)
                _, shifted = self.card("17 │")
                self.assertEqual(list(range(11, 18)), excerpt(shifted))
                self.assertFalse(any("▶" in text for text in shifted.values()))
                self.assertEqual({y: s for y, s in rows.items() if "│" not in s},
                                 {y: s for y, s in shifted.items() if "│" not in s})
                self.assertEqual(self.origin, source_identity(editor.snapshot()))
                editor.keys(mouse(first + 8, x, 65))
                _, rows = self.card("10 / 17")
                self.assertEqual(list(range(8, 15)), excerpt(rows))
                self.assertIn("test_row_02", rows[first])
                self.assertIn("test_row_10", rows[first + 8])
                editor.keys(mouse(first, x, 64))
                self.card("9 / 17")
                self.assertEqual(self.origin, source_identity(editor.snapshot()))
                # A keyboard move between clicks breaks the gesture even
                # when Vim delivers the next press as <2-LeftMouse>.
                editor.keys(mouse(first + 1, x) + "\x0e" + mouse(first + 1, x))
                self.card("4 / 17")
                self.assertEqual(self.origin, source_identity(editor.snapshot()))
                editor.keys(mouse(first + 7, x) * 2)
                jumped = editor.state_where(lambda s: (s["line"], s["column"]) == (9, 5))
                self.assertEqual(self.origin["window"], jumped["window"])
                self.assertEqual(0, jumped["workbench"]["task"]["id"])
                self.assertEqual([], editor.gui_frame()["popups"])
                self.doCleanups()

    def test_preview_edges_keyboard_and_cancel(self):
        editor = self.start(HOSTS[0])
        position = "[win_getid(), winsaveview(), getreg('\"'), getqflist({'id':0,'changedtick':0})]"
        before = self.fixture.capture(editor, position)
        quick_query(editor, "[test")
        x, rows = self.card("1 / 17")
        body = min(y for y, s in rows.items() if "│" in s)
        # Upper bound, then one notch back. Neither the heading nor the
        # footer/padding can take a wheel event on behalf of the excerpt.
        editor.keys(mouse(body, x, 64) + mouse(body - 1, x, 65) + mouse(body + 7, x, 65) +
                    mouse(body, x - 5, 65) + mouse(body, x, 65))
        _, rows = self.card("8 │")
        self.assertEqual(list(range(2, 9)), excerpt(rows))
        editor.keys("\x1b[6~")  # PageDown still navigates results.
        _, rows = self.card("9 / 17")
        self.assertEqual(list(range(7, 14)), excerpt(rows))
        editor.keys(mouse(body + 6, x, 65) * 6)
        _, rows = self.card("18 │")
        self.assertEqual(list(range(12, 19)), excerpt(rows))
        editor.keys(mouse(body + 6, x, 64) * 3)
        _, rows = self.card("9 │")
        self.assertEqual(list(range(9, 16)), excerpt(rows))
        self.assertTrue(any("▶" in s and "test_row_09" in s for s in rows.values()))
        editor.keys("\x0e")
        _, rows = self.card("10 / 17")
        self.assertEqual(list(range(8, 15)), excerpt(rows))
        editor.keys(mouse(body, x, 64) * 2)
        _, rows = self.card("6 │")
        self.assertEqual(list(range(6, 13)), excerpt(rows))
        editor.keys("\x1b")
        editor.wait(lambda m: m.get("event") in ("render", "render_delta") and m.get("popups") == [])
        self.assertEqual(self.origin, source_identity(editor.snapshot()))
        self.assertEqual(before, self.fixture.capture(editor, position))

    def test_preview_scroll_keeps_enter_target(self):
        editor = self.start(HOSTS[0])
        quick_query(editor, "[test")
        x, rows = self.card("1 / 17")
        body = next(y for y, s in rows.items() if "▶" in s)
        first = next(y for y, s in rows.items() if "›" in s)
        # Scrolling between two clicks must disarm double-click activation.
        editor.keys(mouse(first + 1, x) + mouse(body, x, 65) * 4 + mouse(first + 1, x))
        _, rows = self.card("11 │")
        self.assertEqual(list(range(5, 12)), excerpt(rows))
        self.assertFalse(any("▶" in s for s in rows.values()))
        self.assertEqual(self.origin, source_identity(editor.snapshot()))
        editor.keys("\r")
        jumped = editor.state_where(lambda s: (s["line"], s["column"]) == (3, 5))
        self.assertEqual(self.origin["window"], jumped["window"])
        self.assertEqual([], editor.gui_frame()["popups"])

    def test_preview_projects_only_source_colors_after_tabs_and_wide_text(self):
        editor = self.start("forge")
        editor.ex('call setline(1, "# 中文\\t小计 = 5") | hi SampleInk guifg=#94cfaa')
        editor.ex("hi Comment gui=italic | hi LineNr guifg=#8a97b2 gui=NONE")
        for name, column, length in [("SimpleTreeSitter_TSFixture", 10, 6), ("OtherPlugin", 19, 1)]:
            editor.ex(f"call prop_type_add('{name}', {{'highlight':'SampleInk','priority':11}}) | "
                      f"call prop_add(1,{column},{{'type':'{name}','length':{length}}})")
        quick_query(editor, "[test")
        _, rows = self.card("1 / 17")
        self.assertTrue(any("# 中文  小计 = 5" in text for text in rows.values()))
        runs = editor.gui_frame()["popups"][0]["runs"]
        gutter = next(run for run in runs if "│" in run["text"])
        self.assertEqual(0x8a97b2, gutter["style"]["foreground"])
        self.assertFalse(gutter["style"]["italic"])
        ink = [run for run in runs if run["style"]["foreground"] == 0x94cfaa]
        self.assertEqual("小计", "".join(run["text"] for run in ink))
        self.assertEqual(4, sum(run["cells"] for run in ink))

    def test_double_click_current_row_without_repainting_it(self):
        editor = self.start("aether")
        editor.ex("let g:picker_changes = 0")
        editor.ex("autocmd User JTermVim9PopupChanged let g:picker_changes += 1")
        quick_query(editor, "[test")
        x, rows = self.card("1 / 17")
        first = next(y for y, text in rows.items() if "›" in text)
        editor.keys(mouse(first, x) * 2)
        jumped = editor.state_where(lambda s: (s["line"], s["column"]) == (2, 5))
        self.assertEqual(self.origin["window"], jumped["window"])
        self.assertEqual([], editor.gui_frame()["popups"])
        # Only the open and close need to publish a change.
        self.assertEqual(2, self.fixture.capture(editor, "g:picker_changes"))

    def test_removed_target(self):
        editor = self.start(HOSTS[0])
        # Remove the provider after painting its rows, without changing the
        # source window or changedtick. Enter and double-click must recheck it.
        editor.ex("autocmd User JTermVim9PopupChanged ++once let g:vimrc_discover_tests = 0")
        quick_query(editor, "[test")
        x, rows = self.card("1 / 17")
        first = next(y for y, text in rows.items() if "›" in text)
        editor.keys(mouse(first + 3, x) * 2)
        editor.wait(lambda m: m.get("event") in ("render", "render_delta") and m.get("popups") == [])
        self.assertEqual([], editor.gui_frame()["popups"])
        self.assertEqual(self.origin, source_identity(editor.snapshot()))

    def test_setup(self):
        editor = self.start(HOSTS[0])
        editor.ex("VimrcTestSetup")
        x, rows = self.card("只对可信项目启用")
        cargo = next(y for y, text in rows.items() if "cargo test" in text)
        pytest = next(y for y, text in rows.items() if "python3 -m pytest" in text)
        editor.keys(mouse(cargo, x))
        self.card("› 1.")
        editor.keys(mouse(pytest, x) * 2)
        editor.wait(lambda m: m.get("event") in ("render", "render_delta") and m.get("popups") == [])
        self.assertEqual(["pytest", "idle"], self.fixture.capture(
            editor, "[VimrcTestIndex().runner, VimrcTaskState().phase]"))
        self.assertEqual(self.origin, source_identity(editor.snapshot()))

    def test_debug_locals(self):
        editor = self.start(HOSTS[0])
        # Use a fixed DAP stop so this test needs no adapter or Python project.
        script = self.fixture.root / "panel.vim"
        script.write_text(f"""vim9script
import {bridge.vim_string(ROOT / 'config/debug/panel.vim')} as Panel
Panel.Render({{epoch: 1, phase: 'paused', reason: 'step', name: 'pick', note: '', frame: 0,
  frames: [{{name: 'example', file: expand('%:p'), line: 2, column: 1}}], trail: [], pins: {{}},
  variables: [{{name: 'a', type: 'int', value: '1', ref: 0}},
              {{name: 'b', type: 'str', value: '中文', ref: 0}}]}}, 'locals', true)
""")
        editor.ex("source panel.vim")
        x, rows = self.card("b = 中文")
        selected = next(y for y, text in rows.items() if "b = 中文" in text)
        editor.keys(mouse(selected, x) * 2)
        self.card("b  ·  str")
        self.assertEqual(self.origin, source_identity(editor.snapshot()))


if __name__ == "__main__":
    unittest.main()
