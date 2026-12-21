#!/usr/bin/env python3
"""Optional PTY tests against a sibling jterm_core runtime, with no GUI launch.

Run with python3 -B test/terminal_bridge.py. Each case uses its own Vim, HOME,
project and authenticated loopback connection. No network install or LSP.
"""

import os
from pathlib import Path
import sys
import unittest

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = Path(os.environ.get("JTERM_CORE_ROOT", ROOT.parent / "jterm_core")) / "runtime/vim9"
if not (RUNTIME / "test_vimrc_workbench.py").is_file():
    raise SystemExit("Set JTERM_CORE_ROOT to the checkout used by your terminal")
sys.path.insert(0, str(RUNTIME))
os.environ["VIM9_TEST_VIMRC"] = str(ROOT)
os.environ.setdefault("VIM9_TEST_SIMPLE_ROOT", str(ROOT.parent))
import test_vimrc_workbench as bridge  # noqa: E402

HOSTS = ("anvil", "forge", "ember", "frost", "aether")


class TerminalBridge(unittest.TestCase):
    def test_workbench(self):
        self.assertTrue(bridge.AVAILABLE, "Needs Vim 9.1+, SimpleCC, SimpleGit and SimpleWhichKey")
        for protocol, suffix in ((1, ""), (9, ""), (9, "-kitty")):
            for host in HOSTS:
                with self.subTest(term=host + suffix, protocol=protocol):
                    fixture = bridge.VimrcWorkbenchTests()
                    fixture.setUp()
                    try:
                        self.exercise(fixture, host, suffix, protocol)
                    finally:
                        fixture.tearDown()

    def exercise(self, fixture, host, suffix, protocol):
        editor = fixture.editor(authenticate=False, extra_env={"TERM_PROGRAM": host + suffix})
        self.assertFalse(editor.state)
        editor.send({"action": "auth", "token": editor.token, "protocol": 1, "render_protocol": protocol})
        editor.wait(lambda m: m.get("event") == "state")
        initial = editor.snapshot()
        self.assertTrue(initial["workbench"]["native"])
        info = fixture.capture(editor, "[g:VimrcTerminalHost(), g:jterm_vim9_render_protocol, g:test_ready_count]")
        self.assertEqual(info, [host.capitalize(), protocol, 1])

        def ordinary(line, column):
            state = editor.snapshot()
            for key in ("window", "buffer", "changedtick"):
                self.assertEqual(state[key], initial[key])
            self.assertEqual((state["mode"], state["line"], state["column"]), ("n", line, column))
            frame = editor.gui_frame()
            self.assertTrue(frame["supported"], frame["fallback_reason"])

        ordinary(1, 1)
        editor.ex("VimrcGo :2:4")
        ordinary(2, 4)
        # Launch from the real host's existing closed vocabulary. In a
        # compatibility frame Vim must still receive the user's next key.
        fixture.workbench(editor, "simple_workbench")
        editor.state_where(lambda state: state["filetype"] == "vimrcreport")
        editor.screen.clear()
        editor.keys("f")
        fixture.assert_pty_text(editor, "快速导航".encode())
        editor.keys(":1:3")
        fixture.assert_pty_text(editor, "跳转".encode())
        editor.keys("\r")
        editor.state_where(lambda state: state["line"] == 1 and state["column"] == 3)
        ordinary(1, 3)

        editor.screen.clear()
        editor.ex("VimrcActions")
        fixture.assert_pty_text(editor, b"Simple")
        editor.keys("zzzzzzzz")
        fixture.assert_pty_text(editor, "无匹配动作".encode())
        editor.screen.clear()
        editor.keys("\x15simple_workbench")
        fixture.assert_pty_text(editor, b"VimrcWorkbench")
        # Ctrl-F pins a validated ID in the session. Closing a popup must
        # restore rendering before a second leader sequence is delivered.
        frame = editor.gui_frame()
        editor.keys(b"\x06\x1b")
        editor.wait(lambda msg: msg.get("event") == "render" and msg.get("supported")
                    and msg["revision"] > frame["revision"], timeout=5)
        ordinary(1, 3)
        self.assertEqual(fixture.capture(editor, "g:vimrc_action_favorites"), ["simple_workbench"])
        editor.screen.clear()
        editor.keys(" vF")
        fixture.assert_pty_text(editor, b"VimrcWorkbench")
        editor.keys("\r")
        editor.state_where(lambda state: state["filetype"] == "vimrcreport")
        editor.keys("q")
        editor.state_where(lambda state: state["buffer"] == initial["buffer"])
        ordinary(1, 3)

        editor.ex("VimrcActions")
        frame = editor.gui_frame()
        editor.keys(b"\x1b")
        editor.wait(lambda msg: msg.get("event") == "render" and msg.get("supported")
                    and msg["revision"] > frame["revision"], timeout=5)
        ordinary(1, 3)
        editor.keys(b"A!\x1b")
        editor.state_where(lambda state: state["mode"] == "n" and state["changedtick"] > initial["changedtick"])
        result = fixture.capture(editor, "[getline(1, '$'), len(popup_list()), win_getid(), bufnr()]")
        self.assertEqual(result, [["original line!", "second line"], 0, initial["window"], initial["buffer"]])
        self.assertTrue(editor.gui_frame()["supported"])
        # Search the unsaved source and land on the exact tag byte.
        editor.keys(b"o// TODO(test): unsaved-marker\x1b")
        editor.state_where(lambda state: state["mode"] == "n" and state["line"] == 2)
        editor.screen.clear()
        editor.keys(" sT")
        fixture.assert_pty_text(editor, b"unsaved-marker")
        editor.keys(b"\r")
        editor.state_where(lambda state: state["line"] == 2 and state["column"] == 4)
        result = fixture.capture(editor, "[getline(2), &modified, len(popup_list()), win_getid()]")
        self.assertEqual(result, ["// TODO(test): unsaved-marker", 1, 0, initial["window"]])
        self.assertTrue(editor.gui_frame()["supported"])
        # A Visual pin belongs to this tab, and comparing must never put
        # either the host's source window or its live buffer in diff mode.
        editor.keys("V fM")
        editor.keys("ggV fV")
        editor.state_where(lambda state: state["filetype"] == "vimrcdiskdiff")
        result = fixture.capture(editor, "[getbufline(winbufnr(1), 1, '$'), getline(1, '$'), &diff, &modifiable]")
        self.assertEqual(result, [["// TODO(test): unsaved-marker"], ["original line!"], 1, 0])
        editor.keys("q")
        editor.state_where(lambda state: state["window"] == initial["window"])
        editor.keys(" fX")
        result = fixture.capture(editor, "[exists('t:vimrc_compare_left'), &diff, &modified, bufnr()]")
        self.assertEqual(result, [0, 0, 1, initial["buffer"]])
        self.assertTrue(editor.gui_frame()["supported"])
        # The terminal host should keep seeing the same source and unsaved
        # data across both the zoom and the exact layout restoration.
        editor.ex("vsplit")
        editor.ex("vertical resize 31")
        original = fixture.capture(editor, "[win_getid(), winwidth(0), winrestcmd()]")
        editor.keys(" wz")
        zoomed = fixture.capture(editor, "[win_getid(), winwidth(0)]")
        self.assertEqual(zoomed[0], original[0])
        self.assertGreater(zoomed[1], original[1])
        editor.keys(" wz")
        self.assertEqual(fixture.capture(editor, "[win_getid(), winwidth(0), winrestcmd()]"), original)
        editor.ex("close")
        self.assertEqual(fixture.capture(editor, "[win_getid(), bufnr(), &modified, getline(2)]"),
                         [initial["window"], initial["buffer"], 1, "// TODO(test): unsaved-marker"])
        self.assertTrue(editor.gui_frame()["supported"])
        print(f"{host + suffix} render protocol {protocol} OK", flush=True)


if __name__ == "__main__":
    unittest.main(failfast=True)
