#!/usr/bin/env python3
"""Optional PTY tests against a sibling jterm_core runtime, with no GUI launch.

Run with python3 -B test/terminal_bridge.py. Each case uses its own Vim, HOME,
project and authenticated loopback connection. No network install. The
optional live-symbol test requires Pyright and a built jvide-daemon.
"""

import json
import os
import re
import sys
import tempfile
import time
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = Path(os.environ.get("JTERM_CORE_ROOT", ROOT.parent / "jterm_core")) / "runtime/vim9"
if not (RUNTIME / "test_vimrc_workbench.py").is_file():
    raise SystemExit("Set JTERM_CORE_ROOT to the checkout used by your terminal")
sys.path.insert(0, str(RUNTIME))
os.environ["VIM9_TEST_VIMRC"] = str(ROOT)
# The external PTY harness expects separate runtime roots for each selected
# plugin. Present only its entry script, with autoload shared by all of them.
_suite = tempfile.TemporaryDirectory(prefix="jvide-pty-")
for entry in (ROOT / "runtime/plugin").glob("simple*.vim"):
    runtime = Path(_suite.name) / entry.stem
    (runtime / "plugin").mkdir(parents=True)
    (runtime / "plugin" / entry.name).symlink_to(entry)
    (runtime / "autoload").symlink_to(ROOT / "runtime/autoload", target_is_directory=True)
cc = Path(_suite.name) / "simplecc/test"
cc.mkdir()
(cc / "fake_daemon.sh").symlink_to(ROOT / "test/fixtures/simplecc_daemon.sh")
os.environ["VIM9_TEST_SIMPLE_ROOT"] = _suite.name
DAEMON = next((path for profile in ("release", "debug")
               if (path := ROOT / "target" / profile / "jvide-daemon").is_file()), None)

import test_vimrc_workbench as bridge

HOSTS = ("anvil", "forge", "ember", "frost", "aether")
QUICK_ACTIONS = {"simple_quick_open", "simple_actions", "simple_problems",
                 "simple_finder_windows", "simple_changes", "simple_file_items"}


def source_identity(state):
    return {key: state[key] for key in ("window", "buffer", "changedtick", "line", "column")}


def quick_query(editor, text, state=None, ok=True):
    source = state or editor.snapshot()
    return editor.request("workbench_query", query=text, ok=ok, **source_identity(source))


class TerminalBridge(unittest.TestCase):
    def test_bridge_priority(self):
        # The runtime only inspects the first 144 entries of the full catalog.
        # Every allowlisted ID must have a corresponding priority entry.
        core = (RUNTIME / "bridge.vim").read_text()
        config = (ROOT / "config/workbench/catalog.vim").read_text()
        names = core.split("const LEGACY_WORKBENCH_ACTIONS =", 1)[1].split(
            "const WORKBENCH_SEMANTICS =", 1)
        supported = set(re.findall(r"'(\w+)'", names[0] + names[1].split("]", 1)[0]))
        priority = config.split("const BRIDGE_IDS = {", 1)[1].split("}", 1)[0]
        self.assertEqual(supported, set(re.findall(r"(\w+): 1", priority)))
        self.assertLessEqual(len(supported), 144)

    def test_task_lifecycle(self):
        fixture = bridge.VimrcWorkbenchTests()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        # A trusted local task, supplied by user configuration. No project
        # file is sourced and neither argv nor stdout belongs in task state.
        editor = fixture.editor(plugins=(*bridge.PLUGINS, "simplefinder"), extra_setup=r"""
let g:vimrc_tasks = {}
let g:vimrc_tasks[getcwd()] = {
      \ 'check': ['sh', '-c', 'echo main.txt:2:3:fixture; exit 3'],
      \ 'slow': ['sleep', '30']}
""")
        initial = editor.snapshot()
        self.assertEqual(initial["workbench"]["task"], {"id": 0, "name": "", "phase": "idle"})
        self.assertIn("simple_task_run", initial["capabilities"])

        def choose(number):
            source = source_identity(editor.snapshot())
            request_id = editor.next_id
            editor.next_id += 1
            editor.screen.clear()
            editor.send({"id": request_id, "action": "workbench", "command": "simple_task_run", **source})
            fixture.assert_pty_text(editor, b"2. slow")
            # Wait until inputlist echoes the digit before sending Enter.
            editor.screen.clear()
            editor.keys(str(number))
            fixture.assert_pty_text(editor, str(number).encode())
            editor.keys("\r")
            reply = editor.wait(lambda msg: msg.get("event") == "response" and msg.get("id") == request_id)
            self.assertEqual(reply["ok"], number != 0, reply)

        def observed(run, name, phase):
            return editor.state_where(lambda state: state["workbench"]["task"] == {
                "id": run, "name": name, "phase": phase,
            })

        choose(0)
        self.assertEqual(editor.snapshot()["workbench"]["task"]["phase"], "idle")
        choose(2)
        running = observed(1, "slow", "running")
        self.assertIn("simple_task_stop", running["capabilities"])
        self.assertNotIn("simple_task_run", running["capabilities"])
        fixture.workbench(editor, "simple_task_stop", state=running)
        stopped = observed(1, "slow", "cancelled")
        self.assertNotIn("simple_task_rerun_failed", stopped["capabilities"])
        choose(1)
        failed = observed(2, "check", "failed")
        self.assertIn("simple_task_quickfix", failed["capabilities"])
        fixture.workbench(editor, "simple_task_quickfix", state=failed)
        self.assertEqual(editor.snapshot()["quickfix"]["count"], 1)
        fixture.workbench(editor, "simple_task_rerun_failed")
        observed(3, "check", "failed")
        self.assertEqual(fixture.capture(editor, "g:VimrcTaskState().id"), 3)

    def test_native_single_file_tabs(self):
        fixture = bridge.VimrcWorkbenchTests()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        editor = fixture.editor(plugins=(*bridge.PLUGINS, "simpleline"),
                                extra_env={"TERM_PROGRAM": "forge"})
        editor.snapshot()
        self.assertTrue(fixture.capture(editor, "!empty(&t_cs)"), "restore Vim scroll regions after startup")
        self.assertEqual(fixture.capture(editor, "[g:simpleline_nerdfont, g:simpletree_use_nerdfont]"), [0, 0])
        self.assertEqual(fixture.capture(editor, "&showtabline"), 1)
        editor.ex("badd other.txt")
        editor.pump(0.1)
        self.assertEqual(fixture.capture(editor, "&showtabline"), 2)
        editor.ex("bdelete other.txt")
        editor.pump(0.1)
        self.assertEqual(fixture.capture(editor, "&showtabline"), 1)
        editor.ex("let g:vimrc_native_compact_tabs = 0 | SimpleLineReload")
        self.assertEqual(fixture.capture(editor, "&showtabline"), 2)
        editor.ex("let g:vimrc_native_compact_tabs = 1 | set showtabline=0 | badd other.txt")
        editor.pump(0.1)
        self.assertEqual(fixture.capture(editor, "&showtabline"), 0)

    def test_colors(self):
        for host in HOSTS:
            with self.subTest(term=host):
                fixture = bridge.VimrcWorkbenchTests()
                fixture.setUp()
                try:
                    self.exercise_colors(fixture, host)
                finally:
                    fixture.tearDown()

    def exercise_colors(self, fixture, host):
        source = "accent = 0x38bdf8\n比例 = #fb0 rgb(167 139 250)\n"
        path = fixture.root / "colors.txt"
        path.write_text(source, encoding="utf-8")
        editor = fixture.editor(authenticate=False, extra_env={"TERM_PROGRAM": host})
        editor.send({"action": "auth", "token": editor.token, "protocol": 1, "render_protocol": 9})
        editor.wait(lambda m: m.get("event") == "state")
        editor.ex("edit colors.txt | call cursor(1, 12)")

        def painted(color, popup=False):
            deadline = time.monotonic() + 4
            while True:
                editor.pump(.05)
                frame = editor.gui_frame()
                self.assertTrue(frame["supported"], frame.get("fallback_reason"))
                ink = next((r for r in frame["runs"] if r["line"] == 1
                            and r["byte_start"] <= 11 < r["byte_end"]), {})
                if (ink.get("style", {}).get("background") == color and
                        bool(frame.get("popups")) == popup):
                    return frame
                if time.monotonic() >= deadline:
                    self.fail((host, hex(color), ink, frame.get("popups", [])[:1]))
                time.sleep(.02)

        first = painted(0x38bdf8)
        self.assertTrue(all(w["native_pointer"] and w["native_scroll"] for w in first["windows"]))
        inline = {r["text"]: r["style"]["background"] for r in first["runs"] if r["line"] == 2}
        self.assertEqual(inline["#fb0"], 0xffbb00)
        self.assertEqual(inline["rgb(167 139 250)"], 0xa78bfa)
        editor.keys("ciw0x37e391")
        painted(0x37e391)
        self.assertTrue(editor.snapshot()["mode"].startswith("i"))
        editor.keys(b"\x1b")
        editor.state_where(lambda s: s["mode"] == "n")
        origin = source_identity(editor.snapshot())
        editor.keys(" coL")
        trial = painted(0x47e391, popup=True)
        self.assertEqual(source_identity(editor.snapshot()), origin)
        self.assertEqual(["picker"], [p["kind"] for p in trial["popups"]])
        self.assertTrue(all(not w["native_pointer"] and not w["native_scroll"] for w in trial["windows"]))
        runs = trial["popups"][0]["runs"]
        for hex_value in ("37e391", "47e391"):
            self.assertTrue(any("#" + hex_value in r["text"] and
                                r["style"]["background"] == int(hex_value, 16) for r in runs))
        editor.keys(b"\x1b")
        painted(0x37e391)
        self.assertEqual(source_identity(editor.snapshot()), origin)
        editor.keys(" coLf\r")
        applied = painted(0x47e391)
        self.assertIn("rgb(71, 227, 145)", "".join(r["text"] for r in applied["runs"]))
        editor.keys("u")
        painted(0x37e391)
        self.assertEqual(fixture.capture(editor, "getline(1)"), "accent = 0x37e391")

        # With the native picker open the PTY owns mouse input. Click the
        # actual painted slider endpoint and button glyphs, in screen cells.
        def click(press, release=None):
            for run, code in ((press, "M"), (release or press, "m")):
                editor.keys(f"\x1b[<0;{run['column'] + 1};{run['row'] + 1}{code}")

        def button(glyph):
            return next(r for r in runs if glyph in r["text"])

        editor.keys(" co")
        runs = painted(0x37e391, popup=True)["popups"][0]["runs"]
        click(next(r for r in runs if r["style"]["background"] == 0xffe391))
        painted(0xffe391, popup=True)
        click(button("复"))
        click(button("重"))
        painted(0x37e391, popup=True)
        click(button("取"))
        painted(0x37e391)
        self.assertEqual(fixture.capture(editor, "getreg('\"')"), "0xffe391")

        editor.keys(" coL")
        runs = painted(0x47e391, popup=True)["popups"][0]["runs"]
        click(button("应"), button("重"))
        painted(0x47e391, popup=True)
        click(button("应"))
        painted(0x47e391)
        self.assertEqual(fixture.capture(editor, "getline(1)"), "accent = 0x47e391")
        editor.keys("u")
        painted(0x37e391)
        self.assertEqual(fixture.capture(editor, "getline(1)"), "accent = 0x37e391")
        self.assertEqual(path.read_text(encoding="utf-8"), source)

    def test_file_peek(self):
        for host in HOSTS:
            with self.subTest(term=host):
                fixture = bridge.VimrcWorkbenchTests()
                fixture.setUp()
                try:
                    self.exercise_file_peek(fixture, host)
                finally:
                    fixture.tearDown()

    def exercise_file_peek(self, fixture, host):
        path = fixture.root / "test_login.py"
        text = ("# 登陆\n"
                "def test_first(): pass\n"
                "def test_second():\n"
                "    assert False  # 具体原因\n")
        path.write_text(text, encoding="utf-8")
        selected = fixture.root / "selected.json"
        runner = [sys.executable, "-c",
                  ("import json,sys; from pathlib import Path; "
                   "Path('selected.json').write_text(json.dumps(sys.argv[1:])); "
                   "print('test_login.py:4:5: error: test failed'); sys.exit(1)")]
        editor = fixture.editor(
            authenticate=False, extra_env={"TERM_PROGRAM": host},
            plugins=(*bridge.PLUGINS, "simplefinder", "simpleline"),
            extra_setup="let g:vimrc_tests = {}\nlet g:vimrc_tests[getcwd()] = "
                        + json.dumps({"pytest": runner}) + "\n")
        editor.send({"action": "auth", "token": editor.token, "protocol": 1, "render_protocol": 9})
        editor.wait(lambda m: m.get("event") == "state")
        editor.ex("edit test_login.py | call setqflist([{'bufnr':bufnr(),'lnum':1,'text':'keep'}])")
        state = editor.snapshot()
        self.assertTrue({"simple_file_items", "simple_file_peek"} <= set(state["capabilities"]))
        self.assertNotIn("simple_test_setup", state["capabilities"])  # explicit user config
        self.assertNotIn("具体原因", json.dumps(state, ensure_ascii=False))
        self.assertNotIn("selected.json", json.dumps(state))
        origin = source_identity(state)
        second = next(r for r in state["file_items"] if r["label"] == "test_second")
        peek = dict(origin, query="[test", file_item={"fingerprint":second["fingerprint"]})
        self.assertTrue(editor.gui_frame()["supported"])
        editor.screen.clear()
        editor.request("workbench_peek", **peek)
        fixture.assert_pty_text(editor, "具体原因".encode())
        active = editor.gui_frame()
        self.assertTrue(active["supported"], active.get("fallback_reason"))
        self.assertEqual(["picker"], [p["kind"] for p in active["popups"]])
        card = "".join(r["text"] for r in active["popups"][0]["runs"])
        self.assertIn("具体原因", card)
        self.assertIn("test_second", card)
        self.assertTrue(all(not win["native_pointer"] and not win["native_scroll"]
                            for win in active["windows"]))
        self.assertEqual(source_identity(editor.snapshot()), origin)
        editor.request("workbench_peek", ok=False, **peek)
        editor.request("workbench", command="simple_test_nearest", ok=False, **origin)
        self.assertFalse(selected.exists())
        editor.keys(b"\x1b")
        deadline = time.monotonic() + 3
        while True:
            editor.pump(0.08)
            closed = editor.gui_frame()
            if not closed.get("popups") or time.monotonic() >= deadline:
                break
        self.assertTrue(closed["supported"])
        self.assertEqual(len(closed["popups"]), 0)
        self.assertEqual(source_identity(editor.snapshot()), origin)
        self.assertFalse(selected.exists())
        editor.request("workbench_peek", **peek)
        editor.keys(b"\x12")
        failed = editor.state_where(lambda s: s["workbench"]["task"].get("phase") == "failed")
        self.assertEqual(json.loads(selected.read_text()), ["test_login.py::test_second"])
        self.assertEqual(source_identity(failed), origin)
        self.assertEqual(failed["quickfix"], state["quickfix"])
        fixture.assert_pty_text(editor, "失败位置".encode())
        editor.keys(b"\x05")
        jumped = editor.state_where(lambda s: (s["line"], s["column"]) == (4, 5))
        self.assertEqual(jumped["quickfix"], state["quickfix"])
        self.assertTrue(editor.gui_frame()["supported"])
        editor.keys(b"\x0f")
        editor.state_where(lambda s: source_identity(s) == origin)
        # Matching cursor and source text by themselves cannot revive the old
        # row, since it had no test result when the preview was requested.
        editor.request("workbench_peek", ok=False, **peek)
        self.assertEqual(path.read_text(encoding="utf-8"), text)
        self.assertEqual(fixture.capture(editor, "len(popup_list())"), 0)
        # Compatibility paint must still give Vim exclusive input ownership.
        editor.ex("let g:vimrc_native_picker = 0")
        quick_query(editor, "[test second")
        self.assertFalse(editor.gui_frame()["supported"])
        editor.request("workbench", command="simple_test_nearest", ok=False, **origin)
        editor.keys(b"\x03")
        editor.wait(lambda m: m.get("event") == "render" and m.get("supported"))
        self.assertEqual(source_identity(editor.snapshot()), origin)
        self.assertEqual(fixture.capture(editor, "len(popup_list())"), 0)
        print(f"{host}: peek, cancel, run selected test and jump to exact failure OK", flush=True)

    def test_native_file_actions(self):
        fixture = bridge.VimrcWorkbenchTests()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        path = fixture.root / "test_login.py"
        path.write_text("def test_control(): pass\ndef test_second():\n    assert False\n")
        selected = fixture.root / "selected.json"
        runner = [sys.executable, "-c",
                  ("import json,sys; from pathlib import Path; "
                   "Path('selected.json').write_text(json.dumps(sys.argv[1:])); "
                   "print('test_login.py:3:5: error: second failed'); sys.exit(1)")]
        editor = fixture.editor(
            plugins=(*bridge.PLUGINS, "simplefinder", "simpleline"),
            extra_setup="set cmdheight=3\nlet g:vimrc_tests = {}\nlet g:vimrc_tests[getcwd()] = "
                        + json.dumps({"pytest": runner}) + "\n")
        editor.ex("edit test_login.py | call setqflist([{'bufnr':bufnr(),'lnum':1,'text':'keep'}])")
        state = editor.snapshot()
        self.assertIn("simple_file_actions", state["capabilities"])
        origin = source_identity(state)

        def selected_target(snapshot, actions):
            item = next(row for row in snapshot["file_items"] if row["label"] == "test_second")
            self.assertEqual(item["actions"], actions)
            self.assertNotIn("selected.json", json.dumps(snapshot))
            return dict(origin, query="[test second", file_item={"fingerprint": item["fingerprint"]})

        target = selected_target(state, ["run"])
        for conflict in ({"operation": "debug"}, {"operation": "log"}, {"query": "[test control"},
                         {"query": "[test | quit"}, {"line": 2}):
            args = dict(target, operation="run")
            editor.request("workbench_file_action", ok=False, **dict(args, **conflict))
        editor.ex("let g:vimrc_native_file_actions = 0")
        editor.request("workbench_file_action", operation="run", ok=False, **target)
        self.assertNotIn("actions", editor.snapshot()["file_items"][0])
        editor.ex("unlet g:vimrc_native_file_actions")
        self.assertFalse(selected.exists())
        editor.request("workbench_file_action", operation="run", **target)
        failed = editor.state_where(lambda s: s["workbench"]["task"].get("phase") == "failed")
        self.assertEqual(json.loads(selected.read_text()), ["test_login.py::test_second"])
        self.assertEqual(source_identity(failed), origin)
        self.assertEqual(failed["quickfix"], state["quickfix"])
        self.assertEqual(fixture.capture(editor, "len(popup_list())"), 0)
        editor.request("workbench_file_action", operation="run", ok=False, **target)
        result = selected_target(failed, ["run", "failure", "log"])
        editor.request("workbench_file_action", operation="log", **result)
        self.assertEqual(editor.snapshot()["filetype"], "vimrctask")
        self.assertIn("second failed", fixture.capture(editor, "getline(2)"))
        editor.ex("close")
        self.assertEqual(source_identity(editor.snapshot()), origin)
        editor.request("workbench_file_action", operation="failure", **dict(result, query="[failed"))
        jumped = editor.snapshot()
        self.assertEqual((jumped["line"], jumped["column"]), (3, 5))
        self.assertEqual(jumped["quickfix"], state["quickfix"])
        self.assertEqual(jumped["workbench"]["task"]["id"], 1)
        editor.keys(b"\x0f")
        editor.state_where(lambda s: source_identity(s) == origin)
        editor.ex("let g:vimrc_tests[getcwd()].pytest = ['false']")
        editor.request("workbench_file_action", operation="run", ok=False, **result)
        self.assertEqual(editor.snapshot()["workbench"]["task"]["id"], 1)

    def test_inspector(self):
        for host in HOSTS:
            with self.subTest(term=host):
                fixture = bridge.VimrcWorkbenchTests()
                fixture.setUp()
                try:
                    self.exercise_inspector(fixture, host)
                finally:
                    fixture.tearDown()

    def exercise_inspector(self, fixture, host):
        source = fixture.root / "test_math.py"
        content = ("class TestMath:\n    def test_sum(self):\n"
                   "        assert 1 + 2 == 3  # 求和\n\ndef test_other(): pass\n")
        source.write_text(content, encoding="utf-8")
        # Use the real asynchronous job path without requiring pytest. Only
        # user configuration supplies this argv recorder, never the project.
        runner = [sys.executable, "-c", ("import sys, json; from pathlib import Path; "
                  "Path('selected.json').write_text(json.dumps(sys.argv[1:]))")]
        selected = fixture.root / "selected.json"
        editor = fixture.editor(
            authenticate=False, extra_env={"TERM_PROGRAM": host},
            plugins=(*bridge.PLUGINS, "simplefinder", "simpleline"),
            extra_setup="set columns=156\nlet g:vimrc_inspector_auto = 1\n"
                        "autocmd VimEnter * let g:start_layout = [winnr('$'), win_getid()]\n"
                        "let g:vimrc_tests = {}\nlet g:vimrc_tests[getcwd()] = "
                        + json.dumps({"pytest": runner}) + "\n")
        editor.send({"action": "auth", "token": editor.token, "protocol": 1, "render_protocol": 9})
        # On a wide screen the authenticated ready event opens the inspector
        # in the background. Closing it suppresses reopening on the next file.
        opened = editor.state_where(lambda s: s["window_count"] == 2 and s["file"] == str(editor.file))
        self.assertTrue(opened["workbench"]["native"])
        self.assertEqual(fixture.capture(editor, "g:start_layout"), [1, opened["window"]])
        frame = editor.gui_frame()
        self.assertTrue(frame["supported"], frame["fallback_reason"])
        self.assertIn("main.txt", "".join(run["text"] for run in frame["runs"]
                                           if run["window"] != opened["window"]))
        editor.keys(" vi")
        editor.state_where(lambda s: s["window_count"] == 1)
        editor.ex("edit test_math.py")
        initial = editor.snapshot()
        self.assertEqual(initial["window_count"], 1)
        self.assertTrue({"simple_inspector", "simple_quick_query_v3", "simple_file_results"}
                        <= set(initial["capabilities"]))
        # Jump to the second declaration straight from native Quick Open.
        # This must not start the runner or change any user lists.
        tests = [item for item in initial["file_items"] if item["kind"] == "test"]
        self.assertEqual([item["line"] for item in tests], [2, 5])
        self.assertNotIn("selected.json", json.dumps(tests))
        pick = dict(query="[test other", file_item={"fingerprint": tests[1]["fingerprint"]},
                    **source_identity(initial))
        editor.request("workbench_pick", **pick)
        jumped = editor.snapshot()
        self.assertEqual((jumped["line"], jumped["column"]), (5, 5))
        self.assertEqual(jumped["quickfix"], initial["quickfix"])
        editor.request("workbench_pick", ok=False, **pick)
        editor.keys(b"\x0f")
        editor.state_where(lambda s: source_identity(s) == source_identity(initial))
        editor.ex("let g:vimrc_native_file_items = 0")
        self.assertNotIn("file_items", editor.snapshot())
        editor.request("workbench_pick", ok=False, **pick)
        quick_query(editor, "[test sum")
        editor.keys("\r")
        editor.state_where(lambda s: s["line"] == 2 and s["column"] == 9)
        editor.keys(b"\x0f")
        editor.state_where(lambda s: source_identity(s) == source_identity(initial))
        editor.ex("let g:vimrc_native_file_items = 1")
        self.assertFalse(selected.exists())
        fixture.workbench(editor, "simple_inspector", state=initial)
        panel = editor.state_where(lambda s: s["filetype"] == "vimrcinspector")
        self.assertEqual(panel["window_count"], 2)
        frame = editor.gui_frame()
        self.assertTrue(frame["supported"], frame["fallback_reason"])
        self.assertIn("test_sum", "".join(run["text"] for run in frame["runs"]
                                          if run["window"] == panel["window"]))
        editor.keys("tp")
        preview = editor.wait(lambda m: m.get("event") in ("render", "render_delta")
                              and m["revision"] > frame["revision"] and m.get("popups"))
        card, = preview["popups"]
        self.assertEqual(card["kind"], "hover")
        self.assertIn("求和", "".join(run["text"] for run in card["runs"]))
        self.assertEqual(editor.snapshot()["window"], panel["window"])
        editor.keys("\r")
        jumped = editor.state_where(lambda s: s["window"] == initial["window"] and s["line"] == 2)
        self.assertEqual(jumped["window_count"], 2)
        self.assertEqual(editor.gui_frame()["popups"], [])
        # Jumping changed just the cursor. A stale native Test button must
        # not run the newly selected declaration behind the user's back.
        stale = fixture.workbench(editor, "simple_test_nearest", state=initial, ok=False)
        self.assertIn("cursor changed", stale["error"])
        self.assertFalse(selected.exists())

        # Move into a different test and run the first *panel* row.
        editor.keys("G")
        editor.state_where(lambda s: s["line"] == 5)
        editor.keys(" vI")
        editor.state_where(lambda s: s["window"] == panel["window"])
        editor.keys("tr")
        finished = editor.state_where(lambda s: s["window"] == initial["window"]
                                      and s["workbench"]["task"]["phase"] == "done")
        self.assertEqual(finished["workbench"]["task"]["name"], "test:pytest:nearest")
        self.assertEqual(json.loads(selected.read_text()), ["test_math.py::TestMath::test_sum"])
        editor.keys(" vI")
        editor.state_where(lambda s: s["window"] == panel["window"])
        editor.keys("q")
        closed = editor.state_where(lambda s: s["window_count"] == 1)
        for key in ("buffer", "window", "changedtick", "quickfix"):
            self.assertEqual(closed[key], initial[key])
        # The five native launchers already know this fixed workbench action.
        # Its inspector shortcut should still target the file behind the report.
        fixture.workbench(editor, "simple_workbench", state=closed)
        editor.state_where(lambda s: s["filetype"] == "vimrcreport")
        editor.keys("i")
        editor.state_where(lambda s: s["filetype"] == "vimrcinspector")
        editor.keys("q")
        editor.state_where(lambda s: s["window"] == initial["window"] and s["window_count"] == 1)
        self.assertTrue(editor.gui_frame()["supported"])
        self.assertEqual(source.read_text(encoding="utf-8"), content)
        print(f"{host}: native inspector, preview, jump and selected test OK", flush=True)

    @unittest.skipUnless(os.getenv("VIMRC_TEST_PYTEST") == "1", "opt-in real pytest runner")
    def test_pytest_quickfix(self):
        """Fail one test, pick its native result, fix the test and rerun it.

        The second test always fails, so a project-wide rerun cannot pass.
        """
        for host in HOSTS:
            with self.subTest(term=host):
                fixture = bridge.VimrcWorkbenchTests()
                fixture.setUp()
                try:
                    self.exercise_pytest(fixture, host)
                finally:
                    fixture.tearDown()

    def exercise_pytest(self, fixture, host):
        path = fixture.root / "test_math.py"
        path.write_text(
            "class TestMath:\n"
            "    def test_sum(self):\n"
            "        assert 1 + 2 == 9\n\n"
            "def test_other():\n"
            "    assert False\n", encoding="utf-8")
        editor = fixture.editor(
            plugins=(*bridge.PLUGINS, "simplefinder"),
            extra_env={"TERM_PROGRAM": host, "PYTEST_DISABLE_PLUGIN_AUTOLOAD": "1"},
            extra_setup="set cmdheight=3\nlet g:vimrc_tests = {}\nlet g:vimrc_tests[getcwd()] = "
                        "{'pytest': [" + bridge.vim_string(Path(sys.executable))
                        + ", '-m', 'pytest', '-q', '--tb=short']}\n")
        editor.ex("edit test_math.py | call cursor(2, 5)")
        initial = editor.snapshot()
        self.assertIn("simple_test_nearest", initial["capabilities"])
        fixture.workbench(editor, "simple_test_nearest", state=initial)

        def finished(number, phase):
            return editor.state_where(lambda s: s["workbench"].get("task") == {
                "id": number, "phase": phase, "name": "test:pytest:nearest"}, timeout=20)

        failed = finished(1, "failed")
        self.assertEqual(failed["quickfix"]["count"], 0)
        self.assertIn("simple_test_results", failed["capabilities"])
        fixture.workbench(editor, "simple_test_results", state=failed)
        state = editor.snapshot()
        self.assertIn("simple_quickfix_results", state["capabilities"])
        quickfix = state["quickfix"]
        self.assertEqual(quickfix["count"], 1)
        row, = quickfix["items"]
        self.assertEqual((row["file"], row["line"]), (str(path), 3))
        target = {key: quickfix[key] for key in ("list_id", "changedtick")}
        target.update(index=row["index"], fingerprint=row["fingerprint"])
        editor.request("workbench_pick", query="&test_math", quickfix=target, **source_identity(state))
        self.assertEqual(editor.snapshot()["line"], 3)
        # Change size too. Python may otherwise reuse a cached failing
        # assertion when both writes have the same one-second timestamp.
        editor.ex("silent s/9/3  # fixed/ | silent write")
        edited = editor.snapshot()
        editor.request("workbench_pick", query="&test_math", quickfix=target,
                       ok=False, **source_identity(edited))
        editor.ex("edit main.txt")
        fixture.workbench(editor, "simple_test_last")
        passed = finished(2, "done")
        self.assertNotIn("simple_test_next", passed["capabilities"])
        self.assertEqual(passed["quickfix"]["list_id"], quickfix["list_id"])
        self.assertEqual(passed["file"], str(editor.file))
        print(f"{host}: pytest failure, native pick, stale refusal, exact rerun OK", flush=True)

    def test_workbench(self):
        self.assertTrue(bridge.AVAILABLE, "Needs Vim 9.1+, SimpleCC, SimpleGit and SimpleWhichKey")
        for plugin in ("simplefinder", "simpleline"):
            self.assertTrue((bridge.PLUGIN_ROOT / plugin / f"plugin/{plugin}.vim").is_file(),
                            f"Missing JVide runtime plugin {plugin}")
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
        editor = fixture.editor(authenticate=False, extra_env={"TERM_PROGRAM": host + suffix},
                                plugins=(*bridge.PLUGINS, "simplefinder", "simpleline"))
        self.assertFalse(editor.state)
        editor.send({"action": "auth", "token": editor.token, "protocol": 1, "render_protocol": protocol})
        editor.wait(lambda m: m.get("event") == "state")
        initial = editor.snapshot()
        self.assertTrue(initial["workbench"]["native"])
        self.assertTrue(QUICK_ACTIONS.issubset(initial["capabilities"]))
        self.assertIn("simple_buffers", initial["capabilities"])
        self.assertIn("simple_quick_query", initial["capabilities"])
        self.assertIn("simple_quick_query_v2", initial["capabilities"])
        self.assertIn("simple_key_search", initial["capabilities"])
        self.assertNotIn("simple_window_zoom", initial["capabilities"])
        info = fixture.capture(editor, "[g:VimrcTerminalHost(), g:jterm_vim9_render_protocol, g:test_ready_count,"
                               " g:simpletabline_superscript_index, g:simpletabline_padding,"
                               " g:simpletabline_path_mode, g:simpletree_responsive_width, &splitkeep]")
        self.assertEqual(info, [host.capitalize(), protocol, 1, 0, 1, "unique", 1, "cursor"])

        def ordinary(line, column):
            state = editor.snapshot()
            for key in ("window", "buffer", "changedtick"):
                self.assertEqual(state[key], initial[key])
            self.assertEqual((state["mode"], state["line"], state["column"]), ("n", line, column))
            frame = editor.gui_frame()
            self.assertTrue(frame["supported"], frame["fallback_reason"])

        ordinary(1, 1)
        editor.screen.clear()
        fixture.workbench(editor, "simple_quick_open", state=initial)
        fixture.assert_pty_text(editor, "快速导航".encode())
        editor.keys(":2:4")
        fixture.assert_pty_text(editor, "跳转".encode())
        editor.keys("\r")
        editor.state_where(lambda s: s["line"] == 2 and s["column"] == 4)
        ordinary(2, 4)
        # Moving the cursor does not change changedtick. An old button must
        # still be rejected, without opening a picker at the new location.
        stale = fixture.workbench(editor, "simple_actions", state=initial, ok=False)
        self.assertIn("cursor changed", stale["error"])
        self.assertIn("cursor changed", quick_query(editor, "~main", initial, ok=False)["error"])
        quick_query(editor, ";no-runs-yet", ok=False)
        self.assertEqual(fixture.capture(editor, "len(popup_list())"), 0)
        # Text supplied through the native picker must survive the round trip
        # as a literal argument. Only the inner picker receives subsequent keys.
        for value in ("~主窗口", "=筛选|let g:injected=1", "%main", "'最近", "?Vimrc"):
            editor.screen.clear()
            source = editor.snapshot()
            quick_query(editor, value, source)
            fixture.assert_pty_text(editor, value[1:].encode())
            frame = editor.gui_frame()
            # A no-match Finder split can render natively without a preview.
            # Problems uses a popup and must keep accepting compatibility input.
            if value.startswith("="):
                self.assertFalse(frame["supported"])
            quick_query(editor, "~other", source, ok=False)
            editor.keys(b"\x1b")
            editor.wait(lambda msg, rev=frame["revision"]: msg.get("event") == "render" and msg.get("supported")
                        and msg["revision"] > rev, timeout=5)
            ordinary(2, 4)
        self.assertEqual(fixture.capture(editor, "exists('g:injected')"), 0)
        for offered in ("simple_problems", "simple_finder_windows"):
            editor.screen.clear()
            fixture.workbench(editor, offered)
            frame = editor.gui_frame()
            self.assertFalse(frame["supported"], offered)
            if offered == "simple_finder_windows":
                fixture.assert_pty_text(editor, b"Windows")
                for key, title in ((b"\x1b[1;2D", b"Recent Files"), (b"\x1b[1;2C", b"Windows")):
                    editor.screen.clear()
                    editor.keys(key)
                    fixture.assert_pty_text(editor, title)
            editor.keys(b"\x1b")
            editor.wait(lambda msg, rev=frame["revision"]: msg.get("event") == "render" and msg.get("supported")
                        and msg["revision"] > rev, timeout=5)
            ordinary(2, 4)
        # Launch from the real host's existing closed vocabulary. In a
        # compatibility frame Vim must still receive the user's next key.
        fixture.workbench(editor, "simple_workbench")
        editor.state_where(lambda state: state["filetype"] == "vimrcreport")
        self.assertIn("Ctrl+Shift+P  %name  =text", fixture.capture(editor, "getline(3)"))
        editor.screen.clear()
        editor.keys("f")
        fixture.assert_pty_text(editor, "快速导航".encode())
        editor.keys(":1:3")
        fixture.assert_pty_text(editor, "跳转".encode())
        editor.keys("\r")
        editor.state_where(lambda state: state["line"] == 1 and state["column"] == 3)
        ordinary(1, 3)

        editor.screen.clear()
        fixture.workbench(editor, "simple_actions")
        fixture.assert_pty_text(editor, b"Simple")
        # z is a mapped prefix. A native menu must handle it literally,
        # even when Vim was already waiting for a mapped key on entry.
        editor.keys("zzz")
        fixture.assert_pty_text(editor, "无匹配动作".encode())
        self.assertNotIn(b"simplewhichkey#Start", editor.screen)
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
        fixture.workbench(editor, "simple_changes")
        editor.state_where(lambda state: state["filetype"] == "vimrcchanges")
        editor.keys("q")
        editor.state_where(lambda state: state["window"] == initial["window"])
        self.assertEqual(fixture.capture(editor, "[getline(1), &modified]"), ["original line!", 1])
        # Search the unsaved source and land on the exact tag byte.
        editor.keys(b"o// TODO(test): unsaved-marker\x1b")
        editor.state_where(lambda state: state["mode"] == "n" and state["line"] == 2)
        editor.screen.clear()
        quick_query(editor, "^@test unsaved")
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
        fixture.workbench(editor, "simple_compare_clear")
        result = fixture.capture(editor, "[exists('t:vimrc_compare_left'), &diff, &modified, bufnr()]")
        self.assertEqual(result, [0, 0, 1, initial["buffer"]])
        self.assertTrue(editor.gui_frame()["supported"])
        # The terminal host should keep seeing the same source and unsaved
        # data across both the zoom and the exact layout restoration.
        editor.ex("vsplit")
        editor.ex("vertical resize 31")
        original = fixture.capture(editor, "[win_getid(), winwidth(0), winrestcmd()]")
        fixture.workbench(editor, "simple_window_zoom")
        zoomed = fixture.capture(editor, "[win_getid(), winwidth(0)]")
        self.assertEqual(zoomed[0], original[0])
        self.assertGreater(zoomed[1], original[1])
        self.assertIn(" ZOOM ", fixture.capture(editor, "simpleline#ActiveStatusline()"))
        editor.keys(" wz")
        self.assertEqual(fixture.capture(editor, "[win_getid(), winwidth(0), winrestcmd()]"), original)
        self.assertNotIn(" ZOOM ", fixture.capture(editor, "simpleline#ActiveStatusline()"))
        editor.ex("close")
        self.assertEqual(fixture.capture(editor, "[win_getid(), bufnr(), &modified, getline(2)]"),
                         [initial["window"], initial["buffer"], 1, "// TODO(test): unsaved-marker"])
        self.assertTrue(editor.gui_frame()["supported"])
        self.direct_results(fixture, editor)
        self.assertEqual(editor.file.read_text(encoding="utf-8"), "original line\nsecond line\n")
        print(f"{host + suffix} render protocol {protocol} OK", flush=True)

    def direct_results(self, fixture, editor):
        # Use a real quickfix entry, including an exact byte column after a
        # multibyte character. Replacing a row leaves the source tick intact.
        editor.ex("call setline(3, '中文 needle') | call cursor(2, 4) | redraw")
        editor.ex("call setqflist([{'bufnr':bufnr(), 'lnum':3, 'col':8, "
                  "'text':'needle 编辑', 'type':'W'}]) | redraw")
        state = editor.snapshot()
        source = source_identity(state)
        diagnostic = next(d for d in state["diagnostics"] if d["text"] == "needle 编辑")
        pick = dict(source, query="=needle", diagnostic=diagnostic)
        editor.request("workbench_pick", **pick)
        moved = editor.snapshot()
        self.assertEqual((moved["buffer"], moved["line"], moved["column"]), (state["buffer"], 3, 8))
        editor.keys(b"\x0f")
        editor.state_where(lambda s: source_identity(s) == source)
        editor.ex("call setqflist([{'bufnr':bufnr(), 'lnum':3, 'col':8, "
                  "'text':'replacement', 'type':'W'}]) | redraw")
        self.assertEqual(source_identity(editor.snapshot()), source)
        editor.request("workbench_pick", ok=False, **pick)
        self.assertEqual(source_identity(editor.snapshot()), source)

        # Navigate to a listed buffer by ID, even when its literal filename
        # contains Ex syntax. An old selection must fail after :bwipeout.
        target = fixture.root / "中文 |let g:injected=1"
        target.write_text("second buffer\n", encoding="utf-8")
        editor.ex("set hidden | execute 'badd ' .. fnameescape(" + bridge.vim_string(target) + ") | redraw")
        row = next(b for b in editor.snapshot()["buffers"] if b["name"] == str(target))
        pick = dict(source, query="%中文", target_buffer=row["id"],
                    target_name=row["name"], target_modified=row["modified"])
        editor.request("workbench_pick", **pick)
        self.assertEqual(editor.snapshot()["buffer"], row["id"])
        editor.keys(b"\x0f")
        editor.state_where(lambda s: source_identity(s) == source)
        editor.ex(f"bwipeout {row['id']} | redraw")
        editor.request("workbench_pick", ok=False, **pick)
        self.assertEqual(source_identity(editor.snapshot()), source)
        self.assertEqual(fixture.capture(editor, "[getline(3), &modified, exists('g:injected'), len(popup_list())]"),
                         ["中文 needle", 1, 0, 0])
        self.assertTrue(editor.gui_frame()["supported"])

    @unittest.skipUnless(os.getenv("VIMRC_TEST_SYMBOLS") == "1", "opt-in Pyright + Tree-sitter")
    def test_live_symbols(self):
        for host in HOSTS:
            with self.subTest(host=host):
                fixture = bridge.VimrcWorkbenchTests()
                fixture.setUp()
                try:
                    self.live_symbols(fixture, host)
                finally:
                    fixture.tearDown()

    def pyright_editor(self, fixture, host, source, *extra_plugins):
        project = fixture.root
        (project / "pyproject.toml").touch()
        (project / "module.py").write_text(source, encoding="utf-8")
        config = project / "servers.json"
        config.write_text(json.dumps({"languageServers": {"pyright": {
            "command": "pyright-langserver", "args": ["--stdio"],
            "filetypes": ["python"], "rootPatterns": ["pyproject.toml"],
        }}}), encoding="utf-8")
        setup = ["let g:simplecc_config_path = " + bridge.vim_string(config)]
        self.assertTrue(DAEMON and os.access(DAEMON, os.X_OK), "Run ./utils/build.sh first")
        setup.extend(["let g:simplecc_daemon_path = " + bridge.vim_string(DAEMON),
                      "let g:simplecc_auto_install = 0", "let g:simpletreesitter_auto_install = 0",
                      "let g:vimrc_peek_timeout = 30000"])
        editor = fixture.editor(authenticate=False, extra_env={"TERM_PROGRAM": host},
                                extra_setup="\n".join(setup),
                                plugins=(*bridge.PLUGINS, "simplefinder", *extra_plugins))
        editor.send({"action": "auth", "token": editor.token, "protocol": 1, "render_protocol": 9})
        editor.wait(lambda m: m.get("event") == "state")
        editor.ex("edit module.py")
        editor.ex("SimpleCCStart")
        return editor

    @unittest.skipUnless(os.getenv("VIMRC_TEST_PEEK") == "1", "opt-in Pyright + call hierarchy")
    def test_live_calls(self):
        for host in HOSTS:
            with self.subTest(host=host):
                fixture = bridge.VimrcWorkbenchTests()
                fixture.setUp()
                try:
                    self.live_calls(fixture, host)
                finally:
                    fixture.tearDown()

    def live_calls(self, fixture, host):
        source = (ROOT / "test/fixtures/terminal_calls.py").read_text(encoding="utf-8")
        editor = self.pyright_editor(fixture, host, source)
        deadline = time.monotonic() + 45
        while not fixture.capture(editor, "g:JVideCanCalls()"):
            self.assertLess(time.monotonic(), deadline, "No Pyright call hierarchy provider")
            editor.pump(0.2)

        def card(*labels):
            deadline = time.monotonic() + 35
            while True:
                editor.pump(0.06)
                frame = editor.gui_frame()
                self.assertTrue(frame["supported"], frame.get("fallback_reason"))
                popups = frame.get("popups", [])
                text = "".join(r["text"] for p in popups for r in p["runs"])
                if bool(labels) == bool(popups) and all(label in text for label in labels):
                    if labels:
                        self.assertEqual(["picker"], [p["kind"] for p in popups])
                        self.assertFalse(any(w["native_scroll"] or w["native_pointer"] for w in frame["windows"]))
                        rows = {}
                        for run in popups[0]["runs"]:
                            rows[run["row"]] = rows.get(run["row"], "") + run["text"]
                        return popups[0]["view"]["column"] + 6, rows
                    return
                self.assertLess(time.monotonic(), deadline, (labels, text))

        editor.ex("set mouse=a ttymouse=sgr | call cursor(8, 6)")
        origin = source_identity(editor.snapshot())
        history = fixture.capture(editor, "getjumplist()")

        def jump(line, column):
            self.assertEqual(source_identity(editor.snapshot()), origin)
            editor.keys(b"\r")
            target = dict(origin, line=line, column=column)
            editor.state_where(lambda s: source_identity(s) == target)
            card()
            editor.keys(b"\x0f")
            editor.state_where(lambda s: source_identity(s) == origin)

        fixture.workbench(editor, "simple_incoming_calls")
        card("调用者 · gross", "module.py:12:5", "module.py:16:5")
        editor.keys("checkout")
        card("筛选 checkout", "module.py:13:16")
        editor.keys(b"\t")
        card("gross / checkout", "test_checkout", "module.py:21:12")
        editor.keys(b"\x0f")
        card("筛选 checkout", "module.py:13:16")
        editor.keys(b"\x1b")
        card()
        self.assertEqual(fixture.capture(editor, "getjumplist()"), history)
        self.assertEqual(fixture.capture(editor, "[getqflist(), getloclist(0)]"), [[], []])
        self.assertEqual(source_identity(editor.snapshot()), origin)
        fixture.workbench(editor, "simple_incoming_calls")
        # Drive the list and excerpt with real SGR mouse sequences. Derive
        # screen positions from this frame, not a fixed popup geometry.
        x, rows = card("调用者 · gross", "module.py:16:5")
        target = next(y for y, text in rows.items() if "module.py:16:5" in text)
        click = f"\x1b[<0;{x + 1};{target + 1}"
        editor.keys(click + "M" + click + "m")
        x, rows = card("› compare", "调用点 1/2", "module.py:17:12")
        body = next(y for y, text in rows.items() if "▶" in text)
        first = min(int(text.partition("│")[0].split()[-1]) for text in rows.values() if "│" in text)
        editor.keys(f"\x1b[<64;{x + 1};{body + 1}M")
        card("› compare", "调用点 1/2", "module.py:17:12", f"{first - 1:3d} │")
        self.assertEqual(source_identity(editor.snapshot()), origin)
        editor.keys(b"\x0a")
        card("调用点 2/2", "module.py:17:23")
        editor.keys(b"\x0b")
        card("调用点 1/2", "module.py:17:12")
        editor.keys(b"\x0a")
        card("调用点 2/2", "module.py:17:23")
        jump(17, 23)

        # Outgoing sites live at the caller. Ctrl-F switches to the callee.
        fixture.workbench(editor, "simple_outgoing_calls")
        card("被调用者 · gross", "tax", "module.py:9:20")
        editor.keys(b"\x06")
        card("声明", "module.py:4:5")
        jump(4, 5)
        fixture.workbench(editor, "simple_outgoing_calls")
        card("被调用者 · gross", "module.py:9:20")
        editor.keys(b"\x14")
        card("调用者 · gross", "module.py:16:5")
        editor.keys("compare")
        card("调用点 1/2", "module.py:17:12")
        editor.keys(b"\x0a\x11")
        card()
        exported = fixture.capture(editor, "getqflist({'title': 0, 'idx': 0, 'items': 0})")
        self.assertEqual((exported["title"], exported["idx"]), ("调用者 · gross", 2))
        self.assertEqual([(r["lnum"], r["col"]) for r in exported["items"]], [(17, 12), (17, 23)])
        self.assertEqual(source_identity(editor.snapshot()), origin)
        self.assertEqual(fixture.capture(editor, "[&modified, getloclist(0)]"), [0, []])
        self.assertEqual((fixture.root / "module.py").read_text(encoding="utf-8"), source)

    @unittest.skipUnless(os.getenv("VIMRC_TEST_PEEK") == "1", "opt-in Pyright + project Peek")
    def test_live_peek(self):
        for host in HOSTS:
            with self.subTest(host=host):
                fixture = bridge.VimrcWorkbenchTests()
                fixture.setUp()
                try:
                    self.live_peek(fixture, host)
                finally:
                    fixture.tearDown()

    def live_peek(self, fixture, host):
        project = fixture.root
        source = ("def render(): pass\n\nclass Canvas:\n    def render(self): pass\n"
                  "\n值 = render()\nCanvas().render()\n")
        editor = self.pyright_editor(fixture, host, source)
        deadline = time.monotonic() + 45
        while not fixture.capture(editor, "g:VimrcCanPeek()"):
            self.assertLess(time.monotonic(), deadline, "Pyright did not start")
            editor.pump(0.2)

        def card(title, expected):
            deadline = time.monotonic() + 35
            while True:
                editor.pump(0.1)
                frame = editor.gui_frame()
                self.assertTrue(frame["supported"], frame.get("fallback_reason"))
                popups = frame.get("popups", [])
                text = "".join(r["text"] for p in popups for r in p["runs"])
                locations = set(re.findall(r"module\.py:(\d+:\d+)", text))
                if title in text and locations == expected and bool(popups) == bool(title):
                    if title:
                        self.assertEqual(["picker"], [p["kind"] for p in popups])
                    return
                self.assertLess(time.monotonic(), deadline, (title, expected, text))

        function = {"1:5", "6:5"}
        method = {"4:9", "7:10"}
        for (line, column), semantic in [((6, 7), function), ((7, 10), method)]:
            editor.ex(f"call cursor({line}, {column})")
            start = editor.snapshot()
            origin = source_identity(start)
            self.assertEqual((origin["line"], origin["column"]), (line, column))
            history = fixture.capture(editor, "getjumplist()")
            fixture.workbench(editor, "simple_peek_references", state=start)
            card("引用", semantic)
            editor.keys(b"\x14")
            card("项目文本", function | method)
            editor.keys(b"\x14")
            card("引用", semantic)
            editor.keys(b"\x1b")
            card("", set())
            self.assertEqual(source_identity(editor.snapshot()), origin)
            self.assertEqual(fixture.capture(editor, "getjumplist()"), history)
            self.assertEqual(fixture.capture(editor, "[&modified, getqflist(), len(popup_list())]"), [0, [], 0])
        self.assertEqual((project / "module.py").read_text(encoding="utf-8"), source)

    def live_symbols(self, fixture, host):
        # The same spelling denotes a module function and a method. Verify
        # routing with real providers, including the final UTF-8 byte column.
        project = fixture.root
        source = ("def render(): pass\n\nclass Canvas:\n    def render(self): pass\n"
                  "\n值 = missing_value\n")
        editor = self.pyright_editor(fixture, host, source, "simpletreesitter")
        deadline = time.monotonic() + 15
        while not fixture.capture(editor, "simplecc#WorkbenchSupports('workspace_symbol')"):
            self.assertLess(time.monotonic(), deadline, "Pyright did not start")
            editor.pump(0.2)
        start = editor.snapshot()
        for text, expected, line, column in (("#:method render", b"[Method]", 4, 9),
                                             ("#:function render", b"[Function]", 1, 5),
                                             ("@Canvas.render", b"Buffer symbols", 4, 9)):
            editor.screen.clear()
            quick_query(editor, text)
            deadline = time.monotonic() + 15
            while expected not in editor.screen:
                self.assertLess(time.monotonic(), deadline, text)
                editor.pump(0.2)
                if text.startswith("#") and b"No results" in editor.screen:
                    # Pyright can advertise the provider before indexing.
                    editor.screen.clear()
                    editor.keys(b"\x12")
            editor.keys(b"\r")
            picked = editor.state_where(lambda s, target=(line, column): s["buffer"] == start["buffer"]
                                        and (s["line"], s["column"]) == target)
            for key in ("window", "changedtick"):
                self.assertEqual(start[key], picked[key], text)
            self.assertTrue(editor.gui_frame()["supported"])
        # SimpleCC publishes the Pyright finding without a quickfix list.
        # The identifier follows a wide character on the same line.
        deadline = time.monotonic() + 15
        while True:
            state = editor.snapshot()
            issue = next((item for item in state["diagnostics"] if "missing_value" in item["text"]), None)
            if issue:
                break
            self.assertLess(time.monotonic(), deadline, "Pyright did not publish the diagnostic")
            editor.pump(0.2)
        self.assertEqual((issue["line"], issue["column"]), (6, 7))
        origin = source_identity(state)
        # The direct file picker uses the same Tree-sitter and Pyright data
        # as the Vim pickers above, including UTF-8 byte columns.
        for query, kind, name, position in (
                ("[error missing_value", "diagnostic", "missing_value", (6, 7)),
                ("@render", "symbol", "render", (1, 5))):
            item = next(row for row in state["file_items"]
                        if row["kind"] == kind and name in row["label"] and row["line"] == position[0])
            editor.request("workbench_pick", query=query,
                           file_item={"fingerprint": item["fingerprint"]}, **origin)
            jumped = editor.snapshot()
            self.assertEqual((jumped["line"], jumped["column"]), position)
            editor.keys(b"\x0f")
            editor.state_where(lambda s: source_identity(s) == origin)
        editor.request("workbench_pick", query="=missing_value", diagnostic=issue, **origin)
        jumped = editor.snapshot()
        self.assertEqual((jumped["buffer"], jumped["line"], jumped["column"]), (start["buffer"], 6, 7))
        editor.keys(b"\x0f")
        editor.state_where(lambda s: source_identity(s) == origin)
        # The inspector reads the same live SimpleCC cache as native Problems.
        # Navigate the actual Pyright entry directly, without a quickfix export.
        editor.keys(" vi")
        panel = editor.state_where(lambda s: s["filetype"] == "vimrcinspector")
        frame = editor.gui_frame()
        self.assertTrue(frame["supported"], frame["fallback_reason"])
        self.assertIn("诊断", "".join(run["text"] for run in frame["runs"]
                                      if run["window"] == panel["window"]))
        editor.keys("d\r")
        picked = editor.state_where(lambda s: s["window"] == origin["window"])
        self.assertEqual((picked["line"], picked["column"]), (issue["line"], issue["column"]))
        self.assertEqual(picked["changedtick"], origin["changedtick"])
        editor.keys(" vi")
        editor.state_where(lambda s: s["window_count"] == 1)
        self.assertEqual(fixture.capture(editor, "getqflist()"), [])
        self.assertEqual(fixture.capture(editor, "[&modified, len(popup_list())]"), [0, 0])
        self.assertEqual((project / "module.py").read_text(encoding="utf-8"), source)


if __name__ == "__main__":
    unittest.main(failfast=True)
