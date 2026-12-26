#!/usr/bin/env python3
"""Exercise the argument list and preview handoff in an interactive Vim."""

import unittest

import terminal_drag


class Arguments(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()
        self.setup = self.pty.file_setup + """
let g:watch_arguments = 1
set t_u7= t_RV= t_RF= t_RB=
"""

    @staticmethod
    def launch(home):
        name = "中文 file[3].txt"
        (home / name).write_text("".join(f"中文 line {n}\n" for n in range(1, 31)))
        (home / "list").write_text(f"text:17:2\n{name}:2:4\nother\n{name}:22:4\n")
        return [terminal_drag.ROOT / "utils/jvide", "--files-from", "list"]

    def test_duplicate_locations_filter_preview_and_visit(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.assertEqual((start["argc"], start["line"]), (4, 17))
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 4)
            self.assertIn(">1 text", menu["args"][0])
            self.pty.send("file 中\x0c")
            first = self.pty.wait(lambda s: "预览 1/2" in s.get("peek_title", ""))
            self.assertIn("2:4", first["peek_title"])
            self.assertEqual(first["marked"], "文")
            self.pty.send("J]")
            second = self.pty.wait(lambda s: "预览 2/2" in s.get("peek_title", ""))
            self.assertIn("22:4", second["peek_title"])
            self.assertEqual(second["pending"], start["pending"])
            self.pty.send("[")
            self.pty.wait(lambda s: "选中 3:1" in s.get("peek_title", ""))
            self.pty.send("]\x1b")
            self.pty.wait(lambda s: s.get("selected") == 2 and not s["preview"])
            self.pty.send("\x15")
            self.pty.wait(lambda s: s.get("selected") == 4)
            self.pty.send("\r")
            result = self.pty.wait(lambda s: not s["popups"] and s["index"] == 3)
            self.assertEqual((result["line"], result["col"]), (22, 4))
            self.assertEqual(result["pending"], {"1": [2, 4]})
            self.pty.send(":previous\r")
            self.pty.wait(lambda s: s["name"] == "other" and s["index"] == 2)

    def test_existing_views_use_their_own_argument_position(self):
        def layout(home):
            command = self.launch(home)
            return command + ["--tabs"]

        with self.pty.editor("ember", self.setup, launch=layout):
            self.pty.send(":VimrcAction simple_arguments\rfile")
            menu = self.pty.wait(lambda s: len(s["args"]) == 2)
            self.assertTrue(menu["args"][0].endswith("2:4"))
            self.assertTrue(menu["args"][1].endswith("22:4"))
            self.pty.send("\t\x0c\r")
            result = self.pty.wait(lambda s: s["index"] == 3 and not s["popups"])
            self.assertEqual((result["line"], result["col"], result["tabs"]), (22, 4, 4))

    def test_export_retains_filtered_order_and_pending_locations(self):
        with self.pty.editor("anvil", self.setup, launch=self.launch) as start:
            self.pty.send(" baFILE\t\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([item[1:] for item in result["exported"]], [[2, 4], [22, 4]])
            self.assertEqual((result["qfidx"], result["pending"]), (2, start["pending"]))
            self.assertEqual(result["exported"][0][0], result["exported"][1][0])

    def test_preview_overrides_pending_first_line_on_repeated_argument(self):
        def launch(home):
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "text:37:2", "text:1:1"]

        with self.pty.editor("forge", self.setup, launch=launch):
            # Select a different column on the previous cursor line. Vim
            # can restore this line itself before the next SafeState.
            self.pty.send(" ba\t\x0c:37:4\r\r")
            result = self.pty.wait(lambda s: s["index"] == 1 and not s["popups"])
            ready = self.pty.wait(lambda s: s["seq"] > result["seq"])
            self.assertEqual((ready["line"], ready["col"], ready["pending"]), (37, 4, {}))

    def test_cancel_save_keeps_original_view(self):
        def launch(home):
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "text:37:2", "text:111:3"]

        with self.pty.editor("anvil", self.setup, launch=launch):
            self.pty.send(":set confirm\rA draft\x1b")
            before = self.pty.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.pty.send(" ba\t\x0c:145:4\r")
            self.pty.wait(lambda s: "选中 145:4" in s.get("peek_title", ""))
            self.pty.send("\rc")
            result = self.pty.wait(lambda s: not s["preview"] and s["args"])
            for key in ("line", "col", "index", "pending", "text", "modified"):
                self.assertEqual(result[key], before[key], key)

    def test_changed_argument_list_blocks_accept(self):
        setup = self.setup + r"""
function! Change(timer) abort
  if filereadable('change')
    call delete('change')
    2argdelete
  endif
endfunction
autocmd VimEnter * call timer_start(25, function('Change'), {'repeat':-1})
"""
        with self.pty.editor("forge", setup, launch=self.launch):
            self.pty.send(" bafile\x0c")
            self.pty.wait(lambda s: s["preview"])
            (self.pty.state.parent / "change").touch()
            self.pty.wait(lambda s: s["argc"] == 3)
            self.pty.send("\r")
            blocked = self.pty.wait(lambda s: not s["preview"])
            self.assertEqual((blocked["name"], blocked["index"], blocked["line"]), ("text", 0, 17))
            self.assertTrue(blocked["args"])

    def test_browse_skips_unavailable_paths_without_losing_selection(self):
        with self.pty.editor("frost", self.setup):
            self.pty.send(":arglocal text missing other\\ file other\r ba\x0c")
            self.pty.wait(lambda s: "预览 1/4" in s.get("peek_title", ""))
            self.pty.send("]")
            peer = self.pty.wait(lambda s: "预览 4/4" in s.get("peek_title", ""))
            self.assertEqual((peer["selected"], peer["index"], peer["name"]), (4, 0, "text"))
            self.pty.send("[")
            self.pty.wait(lambda s: "预览 1/4" in s.get("peek_title", ""))
            self.assertFalse((self.pty.state.parent / "missing").exists())

    def test_local_list_split_and_tab(self):
        with self.pty.editor("xterm", self.setup):
            self.pty.send(":arglocal text other\r:JVideArgs oth\r")
            menu = self.pty.wait(lambda s: len(s["args"]) == 1)
            self.assertGreater(menu["listid"], 0)
            self.pty.send("\x16")
            split = self.pty.wait(lambda s: s["name"] == "other" and s["windows"] == 2)
            self.assertEqual((split["listid"], split["index"]), (menu["listid"], 1))
            self.pty.send(" batext\x0c:52:3\r\x14")
            tab = self.pty.wait(lambda s: s["name"] == "text" and s["tabs"] == 2)
            self.assertEqual((tab["index"], tab["line"], tab["col"]), (0, 52, 3))
            self.pty.send(":tabprevious\r")
            self.pty.wait(lambda s: s["name"] == "other" and not s["popups"])


if __name__ == "__main__":
    unittest.main()
