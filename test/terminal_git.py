#!/usr/bin/env python3
"""Run python3 -B test/terminal_git.py with the checkouts used by terminal_bridge.py.

Build JVide first with ./utils/build.sh.
"""

import os
import subprocess
import unittest

from terminal_bridge import bridge, quick_query, DAEMON


class TerminalGit(unittest.TestCase):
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
