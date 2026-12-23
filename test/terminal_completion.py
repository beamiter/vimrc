#!/usr/bin/env python3
"""Check SimpleCC through real insert-mode completion, PTY keys and native frames."""

import json
import time
import unittest

from terminal_bridge import HOSTS, ROOT, bridge
from test_render_delta import DeltaEditor


class NativeCompletion(unittest.TestCase):
    def start(self, host, offset=0, preference="", columns=120):
        fixture = bridge.VimrcWorkbenchTests()
        fixture.setUp()
        self.addCleanup(fixture.tearDown)
        self.fixture = fixture
        self.requests = fixture.root / "received"
        daemon = fixture.root / "completions"
        daemon.write_text('''#!/usr/bin/env python3
import json, sys
from pathlib import Path
held = None
for wire in sys.stdin:
    r = json.loads(wire)
    with Path(__file__).with_name("received").open("a") as f:
        f.write(wire)
    kind = r["type"]
    if kind == "initialize":
        event = {"type":"initialized"}
    elif kind == "textDocument/completion":
        event = {"type":"completion","generation":17,"items":[
            {"label":"paint_%02d" % i, "insert_text":"paint_%02d" % i,
             "kind":"Method", "detail":"paint_%02d(color)" % i,
             "documentation":"Apply color %02d to the current layer." % i,
             "index": i + 40} for i in range(18)]}
    elif kind == "completionItem/resolve":
        if r["index"] == 40:
            continue
        event = {"type":"completionResolve", "item":{
            "documentation":"Resolved color %02d. 中文" % (r["index"]-40)}}
        if r["index"] == 41:
            held = dict(event, id=r["id"])
            continue
        if held and r["index"] == 42:
            print(json.dumps(dict(event, id=r["id"])), flush=True)
            print(json.dumps(held), flush=True)
            held = None
            continue
    elif kind == "shutdown":
        break
    else:
        continue
    print(json.dumps(dict(event, id=r["id"])), flush=True)
''')
        daemon.chmod(0o700)
        (fixture.home / ".vimrc.before").write_text(preference)
        self.e = e = fixture.editor(
            authenticate=False, editor_class=DeltaEditor, extra_env={"TERM_PROGRAM": host},
            plugins=(*bridge.PLUGINS, "simplepairs"),
            extra_setup=f"""
let g:simplecc_daemon_path = '{daemon}'
let g:simplecc_auto_complete = 1
let g:simplecc_complete_delay = 40
let g:simplecc_complete_resolve_delay = 65
let g:simplecc_complete_buffer_words = 0
autocmd VimEnter * set filetype=rust | call g:VimrcConfigureFiletype() | SimpleCCStart
""")
        e.send({"action":"auth", "token":e.token, "protocol":1, "render_protocol":9})
        e.wait(lambda m: m.get("event") == "state")
        for _ in range(60):
            if fixture.capture(e, "get(g:, 'simplecc_status', '')") == "ready":
                break
            e.pump(.04)
        else:
            self.fail("SimpleCC failed to start")
        # The isolated bridge fixture disables plugin and colorscheme loading.
        e.ex("set background=dark")
        theme = bridge.vim_string(ROOT / "runtime/colors/spacemacs.vim")
        e.ex("execute 'source ' .. fnameescape(" + theme + ")")
        e.ex(f"set pumheight=5 columns={columns}")
        e.ex(f"call setline(1, repeat(' ', {offset}) .. 'layer.') | normal! gg$")
        self.assertTrue(e.gui_frame()["supported"])
        e.keys("Apa")
        return self.frame(lambda f: f.get("completion"))

    def frame(self, check):
        end = time.monotonic() + 4
        while time.monotonic() < end:
            self.e.pump(.025)
            f = self.e.paint
            if f and f["supported"] and check(f):
                return f
        self.fail(f"Last frame {f['mode']} {f.get('fallback_reason')} {f['cursor']} "
                  f"{self.doc(f)!r}, PTY {self.e.screen[-240:]!r}")

    @staticmethod
    def doc(frame):
        return "".join(r["text"] for p in frame.get("popups", [])
                       if p.get("kind") == "completion_documentation" for r in p["runs"])

    @staticmethod
    def selected(frame, label):
        runs = (frame.get("completion") or {}).get("runs", [])
        return any(r["text"] == label and r["style"]["background"] == 0x294568 for r in runs)

    def test_browse_then_accept_on_each_host(self):
        for host in HOSTS:
            with self.subTest(host=host):
                f = self.start(host)
                self.assertEqual(f["completion"]["view"]["rows"], 5)
                self.assertEqual(f["cursor"]["byte_column"], 8)
                e = self.e
                e.keys("\t")
                initial = self.frame(lambda p: self.selected(p, "paint_00") and "Apply color 00" in self.doc(p))
                self.assertEqual(f["cursor"], initial["cursor"])
                e.keys("\t" * 6)
                selected = self.frame(lambda p: self.selected(p, "paint_06") and "Resolved color 06" in self.doc(p))
                self.assertEqual(f["cursor"], selected["cursor"])
                self.assertIn("paint_06(color)", self.doc(selected))
                self.assertNotIn("Apply color 00", self.doc(selected))
                self.assertNotIn("paint_00", [r["text"] for r in selected["completion"]["runs"]])
                e.keys("\r")
                self.frame(lambda p: not p.get("completion") and not p.get("popups")
                           and p["cursor"].get("byte_column") == 14)
                deadline = time.monotonic() + .18
                while time.monotonic() < deadline:
                    e.pump(.025)
                requests = [json.loads(line) for line in self.requests.read_text().splitlines()]
                self.assertEqual(1, sum(r["type"] == "textDocument/completion" for r in requests))
                self.assertFalse(e.paint.get("completion"))
                e.keys("\x1b")
                e.state_where(lambda s: s["mode"] == "n")
                self.assertEqual("layer.paint_06", self.fixture.capture(e, "getline(1)"))
                self.doCleanups()

    def test_pointer_wheel_and_out_of_order_resolve(self):
        for host in HOSTS:
            with self.subTest(host=host):
                start = self.start(host)
                e = self.e
                menu = start["completion"]
                self.assertTrue(menu["scrollbar"])

                def hit(motion, index):
                    e.request("completion_input", menu_id=menu["menu_id"], index=index, motion=motion)

                hit("select", 1)
                self.frame(lambda f: "Apply color 01" in self.doc(f))
                hit("next", 1)
                second = self.frame(lambda f: self.selected(f, "paint_02") and "Resolved color 02" in self.doc(f))
                self.assertEqual(second["cursor"], start["cursor"])
                hit("previous", 1)
                first = self.frame(lambda f: self.selected(f, "paint_01") and "Resolved color 01" in self.doc(f))
                self.assertNotIn("Resolved color 02", self.doc(first))
                requests = [json.loads(line) for line in self.requests.read_text().splitlines()]
                self.assertEqual([41, 42], [r["index"] for r in requests if r["type"] == "completionItem/resolve"])
                hit("accept", 3)
                self.frame(lambda f: not f.get("completion") and not f.get("popups")
                           and f["cursor"].get("byte_column") == 14)
                e.keys("!\x1b")
                state = e.state_where(lambda s: s["mode"] == "n")
                self.assertEqual(state["line"], 1)
                self.assertEqual("layer.paint_03!", self.fixture.capture(e, "getline(1)"))
                self.doCleanups()

    def test_document_sides_and_cancel(self):
        for offset in (0, 83):
            with self.subTest(offset=offset):
                self.start("forge", offset)
                e = self.e
                e.keys("\x1b[B")
                f = self.frame(lambda p: "Apply color 00" in self.doc(p))
                m = f["completion"]["view"]
                d = f["popups"][0]["view"]
                if offset:
                    self.assertLess(d["column"] + d["columns"], m["column"])
                else:
                    self.assertLess(m["column"] + m["columns"], d["column"])
                self.assertEqual(m["row"], d["row"])
                e.keys("\x05\x1b")
                self.frame(lambda p: p["mode"] == "n" and not p.get("completion") and not p.get("popups"))
                self.assertEqual(" " * offset + "layer.pa", self.fixture.capture(e, "getline(1)"))
                self.doCleanups()

    def test_narrow_screen_and_explicit_reopen(self):
        first = self.start("anvil", columns=42)
        e = self.e
        e.keys("\t")
        f = self.frame(lambda p: "Apply color 00" in self.doc(p))
        menu, card = f["completion"]["view"], f["popups"][0]["view"]
        self.assertLess(menu["row"] + menu["rows"], card["row"])
        self.assertLessEqual(card["column"] + card["columns"], 42)
        e.keys("\x05")
        f = self.frame(lambda p: not p.get("completion") and not p.get("popups"))
        self.assertEqual(f["cursor"], first["cursor"])
        e.keys("\t")
        self.frame(lambda p: p.get("completion"))
        e.keys("\t\t\x1b[Z")
        f = self.frame(lambda p: self.selected(p, "paint_00") and "Apply color 00" in self.doc(p))
        self.assertEqual(f["cursor"], first["cursor"])

    def test_vim_insert_while_selecting(self):
        for key, preference in (("\x0e", ""), ("\t", "let g:simplecc_native_completion = 0\n")):
            with self.subTest(key=key):
                self.start("ember", preference=preference)
                self.e.keys(key)
                # Opting out lets Vim show its own info popup. Check the
                # real buffer position even if that popup owns the display.
                self.e.state_where(lambda s: s["mode"].startswith("i") and s["column"] == 15)
                self.e.keys("\x05\x1b")
                self.e.state_where(lambda s: s["mode"] == "n")
                self.assertEqual("layer.pa", self.fixture.capture(self.e, "getline(1)"))
                self.doCleanups()


if __name__ == "__main__":
    unittest.main()
