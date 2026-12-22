#!/usr/bin/env python3
"""Real Vim PTY + authenticated bridge + debugpy/pytest, isolated per run."""

import json
import os
import sys
import time
import unittest

from terminal_bridge import HOSTS, ROOT, bridge, source_identity

SOURCE = '''def price(total, discount):
    result = total - discount
    return result


def test_control():
    raise AssertionError("a focused launch must not run this case")


def test_discount():
    total, discount = 20, 5
    cart = {"商品": "苹果", "count": 3}
    assert price(total, discount) == 16
'''
ADAPTER = ROOT / "target/debugpy/bin/python"


class DebugTest(unittest.TestCase):
    def setUp(self):
        self.assertTrue(ADAPTER.is_file(), "Install debugpy in target/debugpy first")
        self.fixture = bridge.VimrcWorkbenchTests()
        self.fixture.setUp()
        self.addCleanup(self.fixture.tearDown)
        self.root = self.fixture.root
        self.file = self.root / "test_订单.py"
        self.file.write_text(SOURCE, encoding="utf-8")
        (self.root / "pyproject.toml").touch()

    def start(self, extra=""):
        self.e = self.fixture.editor(
            authenticate=False, extra_env={"TERM_PROGRAM": os.getenv("JV_TEST_HOST", HOSTS[0]),
                                           "PYTEST_DISABLE_PLUGIN_AUTOLOAD": "1"},
            plugins=(*bridge.PLUGINS, "simplefinder", "simpleline"),
            extra_setup="let g:vimrc_tests = {}\nlet g:vimrc_tests[getcwd()] = "
                        + json.dumps({"pytest": [sys.executable, "-m", "pytest", "-q"]}) + "\n" + extra)
        self.e.send({"action": "auth", "token": self.e.token, "protocol": 1, "render_protocol": 9})
        self.e.wait(lambda m: m.get("event") == "state")
        self.e.ex("edit test_订单.py | call setqflist([{'bufnr':bufnr(),'lnum':1,'text':'untouched'}])")
        self.initial = self.e.snapshot()
        self.assertIn("simple_debug_test", self.initial["capabilities"])
        self.assertEqual(self.initial["workbench"]["debug_phase"], "idle")

    def debug(self, action, *, state=None, ok=True, epoch=None):
        state = state or self.e.snapshot()
        self.e.request("workbench_debug", command="simple_debug_" + action,
                       debug_epoch=state["workbench"]["debug_epoch"] if epoch is None else epoch,
                       ok=ok, **source_identity(state))

    def wait(self, predicate, reason, timeout=18):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.e.pump(0.085)
            state = self.e.snapshot()
            if predicate(state):
                return state
        last = {field: state.get(field) for field in ["mode", "line", "column", "file", "workbench"]}
        self.fail(f"{reason}: {last} {bytes(self.e.screen[-650:])!r}")

    def phase(self, name, line=None):
        return self.wait(lambda s: s["workbench"].get("debug_phase") == name
                         and (line is None or s["line"] == line), (name, line))

    def card(self, *needles, timeout=5):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            self.e.pump(0.08)
            frame = self.e.gui_frame()
            panels = [p for p in frame.get("popups", []) if p.get("kind") == "picker"]
            content = "".join(r["text"] for p in panels for r in p["runs"])
            if panels and all(needle in content for needle in needles):
                self.assertTrue(frame["supported"])
                self.assertTrue(all(not w["native_pointer"] for w in frame["windows"]))
                return content
        self.fail(f"missing {needles} in {content.strip()!r} ({frame.get('fallback_reason')}); {bytes(self.e.screen[-520:])!r}")

    def test_debug_exact_failure_and_navigate_stack(self):
        self.start()
        e = self.e
        state = self.initial
        row = next(r for r in state["file_items"] if r["kind"] == "test" and r["label"] == "test_discount")
        e.request("workbench_peek", query="[test discount", file_item={"fingerprint": row["fingerprint"]},
                  **source_identity(state))
        self.card("test_discount", "调试")
        e.keys(b"\x12")
        self.wait(lambda s: s["workbench"]["task"].get("phase") == "failed", "test never failed")
        self.card("失败位置", "13:1", "调试")
        e.keys(b"\x02")
        paused = self.phase("paused", 13)
        epoch = paused["workbench"]["debug_epoch"]
        self.assertGreater(epoch, self.initial["workbench"]["debug_epoch"])
        self.assertEqual(paused["quickfix"], state["quickfix"])
        self.assertNotIn("苹果", json.dumps(paused["workbench"], ensure_ascii=False))
        self.card("test_discount", "discount = 5", "total = 20", "cart")
        self.debug("continue", epoch=epoch - 1, ok=False)
        e.request("workbench", command="simple_debug_continue", ok=False, **source_identity(paused))
        e.keys("\r")
        self.card("商品", "苹果", "'count' = 3")
        e.keys("h")
        self.card("discount = 5")
        e.keys("i")
        self.phase("paused", 2)
        self.card("price", "discount = 5")
        e.keys("n")
        self.phase("paused", 3)
        self.card("result = 15")
        self.debug("stack")
        self.card("price", "test_discount", "test_订单.py:13")
        e.keys("j\r")
        self.phase("paused", 13)
        self.card("test_discount", "cart =")
        self.debug("continue", epoch=epoch, ok=False)
        self.debug("continue")
        done = self.phase("failed")
        self.assertEqual(done["quickfix"], state["quickfix"])
        self.assertEqual(done["workbench"]["task"]["id"], 1)
        self.debug("output")
        self.card("1 failed", "test_discount")
        e.keys(b"\x03")
        e.pump(0.2)
        self.assertEqual(self.file.read_text(), SOURCE)

    def test_native_actions_debug_only_the_failed_selection(self):
        self.start()
        e = self.e
        origin = source_identity(self.initial)

        def target(state, query, actions):
            row = next(r for r in state["file_items"] if r["label"] == "test_discount")
            self.assertEqual(row["actions"], actions)
            return dict(origin, query=query, file_item={"fingerprint": row["fingerprint"]})

        run = target(self.initial, "[test discount", ["run", "debug"])
        e.request("workbench_file_action", operation="run", **run)
        failed = self.wait(lambda s: s["workbench"]["task"].get("phase") == "failed", "no test failure")
        self.assertEqual(source_identity(failed), origin)
        e.request("workbench_file_action", operation="debug", ok=False, **run)
        debug = target(failed, "[failed", ["run", "debug", "failure", "log"])
        e.request("workbench_file_action", operation="debug", **debug)
        paused = self.phase("paused", 13)
        self.card("test_discount", "total = 20", "discount = 5")
        self.assertEqual(paused["quickfix"], self.initial["quickfix"])
        self.assertEqual(paused["workbench"]["task"]["id"], 1)
        self.debug("stop")
        self.phase("stopped")
        e.keys(b"\x03")
        e.pump(0.15)
        e.ex("call cursor(1, 1)")
        self.assertEqual(source_identity(e.snapshot()), origin)
        e.request("workbench_file_action", operation="debug", ok=False, **debug)

    def test_file_breakpoints_follow_edits_and_stop(self):
        self.start()
        e = self.e
        e.ex("call cursor(2, 1)")
        self.debug("breakpoint")
        self.assertEqual(self.fixture.capture(e, "len(sign_getplaced(bufnr(), {'group':'JVideBreakpoints'})[0].signs)"), 1)
        e.ex("call append(0, '# move the breakpoint')")
        self.debug("file", ok=False)
        self.assertEqual(self.fixture.capture(e, "sign_getplaced(bufnr(), {'group':'JVideBreakpoints'})[0].signs[0].lnum"), 3)
        e.ex("call append(line('$'), 'print(price(9, 4))') | write | call cursor(1, 1)")
        self.debug("file")
        self.phase("paused", 3)
        self.card("price", "discount = 4", "total = 9")
        self.debug("stop")
        self.phase("stopped")
        e.keys(b"\x03")
        e.pump(0.15)
        self.assertEqual(self.fixture.capture(e, "len(sign_getplaced(bufnr(), {'group':'JVideStopped'})[0].signs)"), 0)
        self.assertEqual(self.fixture.capture(e, "len(sign_getplaced(bufnr(), {'group':'JVideBreakpoints'})[0].signs)"), 1)

    def test_cross_file_step_out_and_return_without_an_extra_window(self):
        helper = self.root / "折扣.py"
        helper.write_text("def price(total):\n    return total - 5\n", encoding="utf-8")
        source = "from 折扣 import price\ntotal = 20\nnet = price(total)\nprint('net', net)\n"
        self.file.write_text(source, encoding="utf-8")
        self.start()
        e = self.e
        e.ex("call cursor(3, 1)")
        self.debug("breakpoint")
        self.debug("file")
        self.phase("paused", 3)
        self.card("total = 20")
        e.keys("i")
        into = self.phase("paused", 2)
        self.assertEqual(into["file"], str(helper))
        self.assertEqual(into["window"], self.initial["window"])
        self.card("折扣.py:2", "total = 20")
        e.keys("o")
        self.wait(lambda s: s["workbench"]["debug_phase"] == "paused"
                  and s["file"] == str(self.file), "step out did not return to the caller")
        self.card("test_订单.py", "total = 20")
        e.keys("c")
        final = self.phase("done")
        self.assertEqual(final["quickfix"], self.initial["quickfix"])
        self.assertEqual(final["window_count"], 1)
        self.debug("output")
        self.card("net 15")
        self.assertEqual(self.file.read_text(encoding="utf-8"), source)

    def test_pin_compare_expand_and_forget_at_end_of_session(self):
        self.file.write_text("alpha = '其他'\ntotal = 20\ntotal -= 5\nprint(total)\n", encoding="utf-8")
        self.start()
        e = self.e
        e.ex("call cursor(3, 1)")
        self.debug("breakpoint")
        self.debug("file")
        self.phase("paused", 3)
        self.card("alpha =", "total = 20")
        e.keys(b"\x1b")
        e.pump(0.25)
        e.keys(" dw")
        before = self.card("★", "total = 20", "alpha =")
        self.assertLess(before.index("★"), before.index("alpha ="))
        e.keys("n")
        state = self.phase("paused", 4)
        after = self.card("★", "total = 15", "← 20")
        self.assertLess(after.index("total = 15"), after.index("alpha ="))
        self.assertNotIn("alpha", json.dumps(state["workbench"]))
        e.keys("d")
        self.card("上一步", "int", "15", "20")
        e.keys("h")
        self.card("← 20")
        e.keys("c")
        self.phase("done")
        self.debug("file")
        self.phase("paused", 3)
        new = self.card("alpha =", "total = 20")
        self.assertNotIn("★", new)
        self.assertNotIn("← 20", new)
        self.debug("stop")
        self.phase("stopped")

    def test_pause_running_program_and_stop_the_real_child(self):
        marker = self.root / "running.pid"
        self.file.write_text("import os, time\nfrom pathlib import Path\n"
                             "Path('running.pid').write_text(str(os.getpid()))\n"
                             "for x in range(300):\n    time.sleep(0.1)\n")
        self.start()
        self.debug("file")
        self.phase("paused", 1)
        self.card("test_订单.py:1")
        self.debug("continue")
        self.wait(lambda state: state["workbench"]["debug_phase"] == "running" and marker.is_file(),
                  "debuggee did not start")
        pid = int(marker.read_text())
        self.debug("pause")
        self.phase("paused")
        self.card("已暂停", "test_订单.py")
        self.e.keys("x")
        self.phase("stopped")
        self.wait(lambda _: not os.path.exists(f"/proc/{pid}"), "debuggee survived Stop", 5)

    def test_late_stop_cannot_steal_input_or_jump_into_another_file(self):
        other = self.root / "notes.py"
        other.write_text("# notes\n")
        self.file.write_text("import time\ntime.sleep(0.45)\nanswer = 42\n")
        self.start()
        e = self.e
        e.ex("call cursor(3, 1)")
        self.debug("breakpoint")
        self.debug("file")
        e.ex("silent edit notes.py | redraw")
        e.keys("A draft")
        state = self.phase("paused")
        e.pump(0.35)
        self.assertEqual(state["file"], str(other))
        self.assertEqual(e.snapshot()["mode"], "i")
        self.assertEqual(e.gui_frame().get("popups"), [])
        e.keys(b"\x1b")
        e.pump(0.25)
        self.assertEqual(self.fixture.capture(e, "getline(1)"), "# notes draft")
        self.debug("stop")
        self.phase("stopped")
        self.assertEqual(other.read_text(), "# notes\n")

    def test_exit_while_stopped_releases_the_debuggee(self):
        marker = self.root / "paused.pid"
        self.file.write_text("import os\nfrom pathlib import Path\n"
                             "Path('paused.pid').write_text(str(os.getpid()))\n"
                             "raise RuntimeError('unwanted continuation')\n")
        self.start()
        self.e.ex("call cursor(4, 1)")
        self.debug("breakpoint")
        self.debug("file")
        self.phase("paused", 4)
        self.card("paused.pid")
        pid = int(marker.read_text())
        self.e.close()
        self.fixture.editors.remove(self.e)
        deadline = time.monotonic() + 6
        while os.path.exists(f"/proc/{pid}") and time.monotonic() < deadline:
            time.sleep(0.05)
        self.assertFalse(os.path.exists(f"/proc/{pid}"), "debuggee survived exiting Vim")

    def test_malformed_adapter_and_reverse_request_are_contained(self):
        # This program implements only enough of the adapter transport to
        # split a UTF-8 code point, coalesce messages, then send bad framing.
        # The real Vim transport must deny the reverse execution request.
        probe = self.root / "local adapter"
        result = self.root / "rejection.json"
        probe.write_text(r'''#!/usr/bin/env python3
import json, sys, time
from pathlib import Path
def read():
    n = int(sys.stdin.buffer.readline().split(b":")[1])
    assert sys.stdin.buffer.readline() == b"\r\n"
    return json.loads(sys.stdin.buffer.read(n))
def frame(packet):
    text = json.dumps(packet,ensure_ascii=False).encode()
    return b"Content-Length: %d\r\n\r\n" % len(text) + text
assert read()["command"] == "initialize"
chunk = frame(dict(seq=1,type="event",event="output",body=dict(category="stdout",output="分段输出\n")))
chunk += frame(dict(seq=2,type="request",command="runInTerminal",arguments={"args":["unavailable"]}))
at = chunk.index("输".encode())+1
sys.stdout.buffer.write(chunk[:at])
sys.stdout.buffer.flush()
time.sleep(.05)
sys.stdout.buffer.write(chunk[at:])
sys.stdout.buffer.flush()
Path(__file__).with_name("rejection.json").write_text(json.dumps(read()))
sys.stdout.buffer.write(b"Content-Length: 99999999\r\n\r\n")
sys.stdout.buffer.flush()
time.sleep(.5)
''', encoding="utf-8")
        probe.chmod(0o700)
        self.start("let g:jvide_debug_adapter_python = " + bridge.vim_string(probe))
        self.debug("file")
        self.phase("failed")
        rejection = json.loads(result.read_text())
        self.assertFalse(rejection["success"])
        self.assertEqual(rejection["request_seq"], 2)
        self.assertEqual(rejection["command"], "runInTerminal")
        self.debug("output")
        self.card("分段输出", "size limit")
        self.assertEqual(self.file.read_text(), SOURCE)


if __name__ == "__main__":
    unittest.main(verbosity=2)
