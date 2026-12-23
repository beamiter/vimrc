#!/usr/bin/env python3
"""Exercise native parameter hints with real Vim edits and controlled LSP replies."""

import json
import time
import unittest

from terminal_bridge import HOSTS, bridge
from test_render_delta import DeltaEditor


class NativeSignature(unittest.TestCase):
    def start(self, host, preference=""):
        fixture = bridge.VimrcWorkbenchTests()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        self.requests = fixture.root / "received"
        daemon = fixture.root / "signature"
        daemon.write_text('''#!/usr/bin/env python3
import json, sys
from pathlib import Path
for line in sys.stdin:
    with Path(__file__).with_name("received").open("a") as out:
        out.write(line)
    r = json.loads(line)
    kind = r["type"]
    if kind == "initialize":
        event = {"type": "initialized"}
    elif kind == "textDocument/signatureHelp":
        event = {"type":"signatureHelp", "signatures":[{
            "label": "paint(left, right)", "parameters":[{"label":"left"},{"label":"right"}],
            "active_parameter": int(r["character"] > 6), "documentation": "Full documentation"}]}
    elif kind == "shutdown":
        break
    else:
        continue
    print(json.dumps(dict(event, id=r["id"])), flush=True)
''')
        daemon.chmod(0o700)
        (fixture.home / ".vimrc.before").write_text(preference)
        self.e = e = fixture.editor(
            authenticate=False, editor_class=DeltaEditor,
            extra_env={"TERM_PROGRAM": host}, plugins=(*bridge.PLUGINS, "simplepairs"),
            extra_setup=f"""
let g:simplecc_daemon_path = '{daemon}'
let g:simplecc_complete_delay = 60
let g:simplecc_auto_complete = 1
autocmd VimEnter * set filetype=rust | SimpleCCStart
""")
        e.send({"action": "auth", "token": e.token, "protocol": 1, "render_protocol": 9})
        e.wait(lambda m: m.get("event") == "state")
        for _ in range(60):
            if fixture.capture(e, "get(g:, 'simplecc_status', '')") == "ready":
                break
            e.pump(0.04)
        else:
            self.fail("SimpleCC failed to start")
        e.ex("call setline(1, 'paint') | normal! gg$")
        self.assertTrue(e.gui_frame()["supported"])
        return fixture

    def signature(self, full=False):
        event = self.e.painted(lambda f: f["supported"] and any(
            p.get("kind") == "signature" for p in f.get("popups", [])), timeout=3)
        card = next(p for p in event["popups"] if p.get("kind") == "signature")
        text = "".join(run["text"] for run in card["runs"])
        self.assertIn("paint(left, right)", text)
        self.assertEqual("Full documentation" in text, full)
        self.assertEqual(event["mode"], "i")
        return event, card

    def test_automatic_argument_and_manual_documentation(self):
        for host in HOSTS:
            with self.subTest(host=host):
                self.start(host)
                e = self.e
                e.keys("A(")
                frame, card = self.signature()
                self.assertEqual(frame["cursor"]["byte_column"], 6)
                self.assertEqual(card["view"]["rows"], 3)
                self.assertIn("paint()", "".join(r["text"] for r in frame["runs"]))
                e.keys("1,")
                e.painted(lambda f: f["cursor"].get("byte_column") == 8 and f.get("popups"))
                _, second = self.signature()
                self.assertNotEqual(second["runs"], card["runs"])
                self.assertEqual(card["view"]["column"], second["view"]["column"])
                e.keys("\x07s")
                e.painted(lambda f: any("Full" in r["text"] for p in f.get("popups", []) for r in p["runs"]))
                self.signature(full=True)
                e.keys("\x1b")
                e.painted(lambda f: f["mode"] == "n" and not f.get("popups"))
                messages = [json.loads(line)["type"] for line in self.requests.read_text().splitlines()]
                self.assertLess(messages.index("textDocument/didChange"), messages.index("textDocument/signatureHelp"))

    def test_preference_disables_automatic_requests(self):
        self.start("anvil", "let g:simplecc_signature_help = 0\n")
        self.e.keys("A(")
        self.e.painted(lambda f: f["mode"] == "i" and f["cursor"].get("byte_column") == 6)
        time.sleep(.20)
        self.assertNotIn("textDocument/signatureHelp", self.requests.read_text())

    def test_argument_delimiters_do_not_race_an_empty_completion(self):
        self.start("forge")
        e = self.e
        e.keys("A(")
        self.signature()
        e.keys("1, ")
        e.painted(lambda f: f["cursor"].get("byte_column") == 9 and f.get("popups"))
        self.signature()
        e.pump(.15)
        messages = [json.loads(line) for line in self.requests.read_text().splitlines()]
        self.assertEqual(9, [m["character"] for m in messages if m["type"] == "textDocument/signatureHelp"][-1])
        self.assertFalse(any(m["type"] == "textDocument/completion" for m in messages))
        e.keys("r")
        for _ in range(20):
            e.pump(.04)
            if "textDocument/completion" in self.requests.read_text():
                break
        self.assertIn("textDocument/completion", self.requests.read_text())

    def test_stepping_over_the_closing_delimiter_retires_the_hint(self):
        fixture = self.start("forge")
        e = self.e
        e.keys("A(")
        self.signature()
        e.keys("1)")
        e.painted(lambda f: f["mode"] == "i" and f["cursor"].get("byte_column") == 8
                  and not f.get("popups"), timeout=3)
        e.keys("\x1b")
        e.state_where(lambda s: s["mode"] == "n")
        self.assertEqual("paint(1)", fixture.capture(e, "getline(1)"))

    def test_insert_leave_cancels_a_pending_request(self):
        self.start("ember")
        self.e.ex("let g:simplecc_complete_delay = 250")
        self.e.keys("A(")
        self.e.painted(lambda f: f["mode"] == "i" and f["cursor"].get("byte_column") == 6)
        self.e.keys("\x1b")
        self.e.painted(lambda f: f["mode"] == "n" and not f.get("popups"))
        time.sleep(.3)
        self.assertNotIn("textDocument/signatureHelp", self.requests.read_text())


if __name__ == "__main__":
    unittest.main()
