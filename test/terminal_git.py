#!/usr/bin/env python3
"""Run python3 -B test/terminal_git.py with the checkouts used by terminal_bridge.py.

Build SimpleGit first, or set SIMPLEGIT_DAEMON to a local executable.
"""

import os
from pathlib import Path
import shutil
import subprocess
import unittest

from terminal_bridge import bridge, quick_query


class TerminalGit(unittest.TestCase):
    def test_changed_search_into_quickfix(self):
        plugin = bridge.PLUGIN_ROOT / "simplegit"
        paths = os.pathsep.join(str(plugin / folder) for folder in ("lib", "target/debug", "target/release"))
        daemon = os.environ.get("SIMPLEGIT_DAEMON") or shutil.which("simplegit-daemon", path=paths)
        self.assertTrue(daemon and os.access(daemon, os.X_OK), "Build SimpleGit or set SIMPLEGIT_DAEMON")
        fixture = bridge.VimrcWorkbenchTests()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)

        def git(*args):
            subprocess.run(["git", *args], check=True, cwd=fixture.root,
                           env={"HOME": str(fixture.home), "PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1"})

        git("init", "-q")
        editor = fixture.editor(plugins=(*bridge.PLUGINS, "simplefinder"),
                                extra_setup="let g:simplegit_daemon_path = " + bridge.vim_string(Path(daemon).resolve()))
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
