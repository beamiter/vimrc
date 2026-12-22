#!/usr/bin/env python3
"""Run python3 -B test/terminal_git.py with the checkouts used by terminal_bridge.py.

Build JVide first with ./utils/build.sh.
"""

import os
import subprocess
import time
import unittest

from terminal_bridge import DAEMON, bridge, quick_query, source_identity


class TerminalGit(unittest.TestCase):
    def test_peek_another_hunk_without_moving_or_writing(self):
        self.check_hunk(direct=False)

    def test_native_diff_for_selected_hunk(self):
        self.check_hunk(direct=True)

    def check_hunk(self, direct):
        self.assertTrue(DAEMON and os.access(DAEMON, os.X_OK), "Run ./utils/build.sh first")
        fixture = bridge.VimrcWorkbenchTests()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)

        def git(*args):
            subprocess.run(["git", *args], check=True, cwd=fixture.root,
                           env={"HOME": str(fixture.home), "PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1"})

        git("init", "-q")
        source = fixture.root / "discount.py"
        source.write_text("first = 10\n" + "\n" * 12 + "last = 20\n")
        git("add", source.name)
        git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-qm", "initial")
        content = "first = 12\n" + "\n" * 12 + "last = 25\n"
        source.write_text(content)
        editor = fixture.editor(authenticate=False, plugins=(*bridge.PLUGINS, "simplefinder"))
        editor.send({"action": "auth", "token": editor.token, "protocol": 1, "render_protocol": 9})
        editor.wait(lambda m: m.get("event") == "state")
        editor.ex("edit discount.py | SimpleGitEnable")
        deadline = time.monotonic() + 10
        while True:
            state = editor.snapshot()
            hunks = [row for row in state.get("file_items", []) if row["kind"] == "hunk"]
            if len(hunks) == 2:
                break
            self.assertLess(time.monotonic(), deadline, "SimpleGit did not publish both hunks")
            editor.pump(0.08)
        self.assertEqual([r["line"] for r in hunks], [1, 14])
        origin = source_identity(state)
        self.assertEqual(origin["line"], 1)
        target = dict(origin, query="[git last", file_item={"fingerprint": hunks[-1]["fingerprint"]})
        if direct:
            self.assertEqual(hunks[-1]["actions"], ["diff"])
            editor.request("workbench_file_action", operation="run", ok=False, **target)
            editor.screen.clear()
            editor.request("workbench_file_action", operation="diff", **target)
        else:
            editor.request("workbench_peek", **target)
            card = editor.gui_frame()["popups"][0]
            self.assertEqual(card["kind"], "picker")
            self.assertIn("差异", "".join(run["text"] for run in card["runs"]))
            editor.screen.clear()
            editor.keys(b"\x04")
        fixture.assert_pty_text(editor, b"last = 20")
        frame = editor.gui_frame()
        self.assertTrue(frame["supported"], frame.get("fallback_reason"))
        diff = "".join(r["text"] for p in frame["popups"] for r in p["runs"])
        self.assertIn("-last = 20", diff)
        self.assertIn("+last = 25", diff)
        # Git can include the first assignment as a function context in @@.
        self.assertNotIn("-first =", diff)
        self.assertNotIn("+first =", diff)
        self.assertEqual(diff.count("@@"), 2)
        now = editor.snapshot()
        self.assertEqual(source_identity(now), origin)
        self.assertEqual(now["quickfix"], state["quickfix"])
        self.assertEqual(source.read_text(), content)

    def test_changed_search_into_quickfix(self):
        self.assertTrue(DAEMON and os.access(DAEMON, os.X_OK), "Run ./utils/build.sh first")
        fixture = bridge.VimrcWorkbenchTests()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)

        def git(*args):
            subprocess.run(["git", *args], check=True, cwd=fixture.root,
                           env={"HOME": str(fixture.home), "PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1"})

        git("init", "-q")
        editor = fixture.editor(plugins=(*bridge.PLUGINS, "simplefinder"))
        git("add", "main.txt")
        git("-c", "user.name=Fixture", "-c", "user.email=test@example.invalid", "commit", "-qm", "initial")
        # Ignore the test harness's untracked configuration and state files.
        (fixture.root / ".git/info/exclude").write_text("*\n", encoding="utf-8")
        original = editor.file.read_bytes()
        # The filter must skip the first match. Neither match exists on disk.
        editor.ex("call setline(1, ['TODO other', '中文 TODO 结果']) | redraw")
        source = editor.snapshot()
        self.assertIn("simple_quick_query_v2", source["capabilities"])
        quick_query(editor, "+TODO", source)
        results = editor.state_where(lambda state: state["quickfix"]["count"] == 2)
        self.assertIn("simple_finder_quickfix", results["capabilities"])
        editor.screen.clear()
        quick_query(editor, "&结果")
        fixture.assert_pty_text(editor, "结果".encode())
        editor.keys("\r")
        picked = editor.state_where(lambda state: state["buffer"] == source["buffer"] and state["line"] == 2)
        self.assertEqual(picked["column"], 8)  # 1-based UTF-8 byte column of TODO.
        self.assertEqual(picked["changedtick"], source["changedtick"])
        self.assertEqual(fixture.capture(editor, "[getline(2), &modified]"), ["中文 TODO 结果", 1])
        self.assertEqual(editor.file.read_bytes(), original)


if __name__ == "__main__":
    unittest.main()
