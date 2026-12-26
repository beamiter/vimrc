#!/usr/bin/env python3
"""Open a full read-only preview from a real terminal SimpleFinder panel."""

import json
import os
import unicodedata
import unittest

import terminal_drag


F4 = "\x1bOS"
HOSTS = ("anvil", "forge", "ember", "frost", "aether-kitty")


class Expand(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()

    def preview(self, marker):
        return self.pty.wait(lambda s: marker in s.get("peek_title", ""))

    def test_side_pick_scroll_search_cancel_and_reopen(self):
        for host in HOSTS:
            with self.subTest(host=host), self.pty.editor(host, self.pty.finder_setup) as source:
                if not source["key_input"]:
                    self.skipTest("Preview clicks require KeyInputPre")
                self.pty.send("80G0i改\x1b08l:SimpleFinderBuffers text\r")
                menu = self.pty.wait(lambda s: "80:11 [+]" in s["finder_title"])
                self.assertIn("F4 放大", menu["finder_note"])
                pos = menu["finder_pos"]
                row = pos["core_line"] + menu["finder_rows"].index(self.pty.source[80])
                col = pos["core_col"] + 10  # Right half of 文.
                self.pty.mouse("down", row, col)
                self.pty.mouse("up", row, col)
                self.pty.wait(lambda s: "选中 81:11" in s["finder_title"])
                self.pty.send(f"\x1b[<65;{col};{row}M")
                picked = self.pty.wait(lambda s: s["finder_rows"][0] == menu["finder_rows"][1])
                self.pty.send(F4)
                big = self.preview("81:11")
                self.assertEqual((big["marked"], big["popups"]), ("文", 2))
                self.pty.send("/083\r")
                self.preview("83:1")
                self.pty.send("\x1b")
                back = self.pty.wait(lambda s: not s["preview"] and s["finder_pos"])
                for state in (big, back):
                    for field in ("win", "results", "finder_title", "finder_rows", "finder_marks",
                                  "finder_query", "peers", "line", "col", "windows"):
                        self.assertEqual(state[field], picked[field], field)
                self.pty.send(F4)
                self.preview("81:11")
                if host == "anvil":
                    # Reflow may close the side popup while the full one
                    # still shows the originally clicked destination.
                    self.pty.resize(60)
                    self.pty.wait(lambda s: not s["finder_pos"] and "81:11" in s.get("peek_title", ""))
                self.pty.send("\r")
                opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
                self.assertEqual((opened["origin"], opened["line"], opened["col"]), (source["origin"], 81, 11))
                self.assertTrue(opened["modified"])

    def test_swatch_tap_enlarges_at_exact_byte_then_opens_color_picker(self):
        setup = self.pty.finder_setup + "\nlet g:watch_finder_colors = 1"
        row = "\t中文 #ff3333 0x112233"
        for host in HOSTS:
            with self.subTest(host=host), self.pty.editor(host, setup) as source:
                if not source["key_input"]:
                    self.skipTest("Preview clicks require KeyInputPre")
                self.pty.resize(150, height=26)
                self.pty.wait(lambda s: len(s["strip"]) == 150)
                path = self.pty.state.parent / "palette.txt"
                contents = "first\n" + (row + "\n") * 2
                path.write_text(contents)
                self.pty.send(":badd palette.txt\r:SimpleFinderBuffers palette\r")
                menu = self.pty.wait(lambda s: len(s["finder_swatches"]) == 4)
                self.assertEqual([m[:3] for m in menu["finder_swatches"][:2]],
                                 [[2, 9, "#ff3333"], [2, 17, "0x112233"]])
                pos = menu["finder_pos"]
                y, x = pos["core_line"] + 1, pos["core_col"] + 8 + 4 + 1 + 2
                # Wayland can report movement within the original cell.
                for event in ("down", "drag", "up"):
                    self.pty.mouse(event, y, x)
                side = self.pty.wait(lambda s: "选中 2:11" in s["finder_title"])
                first, other, same, _ = side["finder_swatches"]
                self.assertEqual(first[3][0], same[3][0])  # Row highlight below the color.
                self.assertNotEqual(first[3][0], other[3][0])
                self.assertNotEqual(first[3][0], first[3][2])  # Picked 'f' above both.
                self.pty.send(F4)
                big = self.preview("颜色 2:11 #ff3333")
                self.assertIn("e 调色", big["peek_title"])
                self.assertEqual(big["marked"], "f")
                self.pty.send("e")
                editor = self.pty.wait(lambda s: s["finder_picker"])
                self.assertEqual((editor["origin"], editor["name"], editor["line"], editor["col"]),
                                 (source["origin"], path.name, 2, 9))
                self.pty.send("\x1b")
                unchanged = self.pty.wait(lambda s: not s["popups"])
                self.assertFalse(unchanged["modified"])
                self.assertEqual(path.read_text(), contents)

    def test_swatch_clip_scroll_drag_and_return(self):
        # The second token begins at cell 33 in the popup (tabstop=8)
        # but cell 29 in the panel (tabstop=4). Only a return reveals it.
        lines = ["x" * 180 + "中文 #123abc", "\t" + "x " * 12 + "0x112233", "rgb(4, 5, 6)"] + ["end"] * 30
        setup = self.pty.finder_setup + "\nlet g:watch_finder_colors = 1"
        with self.pty.editor("ember", setup, lines=lines) as source:
            if not source["key_input"]:
                self.skipTest("Preview clicks require KeyInputPre")
            self.pty.send(":SimpleFinderBuffers text:1:190\r")
            menu = self.pty.wait(lambda s: len(s["finder_swatches"]) == 2)
            excerpt = menu["finder_rows"][0]
            self.assertTrue(excerpt.startswith("…"))
            self.assertEqual(menu["finder_swatches"][0][:3],
                             [1, excerpt.encode().index(b"#") + 1, "#123abc"])
            pos = menu["finder_pos"]
            y, x = pos["core_line"] + 1, pos["core_col"] + 2
            for event, offset in (("down", 0), ("drag", 1), ("drag", 0), ("up", 0)):
                self.pty.mouse(event, y, x + offset)
            self.pty.send(f"\x1b[<65;{x};{y}M")
            scrolled = self.pty.wait(lambda s: s["finder_rows"][0] == lines[1])
            self.assertNotIn("选中", scrolled["finder_title"])
            self.assertEqual([m[:3] for m in scrolled["finder_swatches"]],
                             [[2, 1, "rgb(4, 5, 6)"]])
            self.pty.send(F4 + "c\x0c")
            back = self.pty.wait(lambda s: "选中 2:26" in s["finder_title"])
            excerpt = back["finder_rows"][1]
            self.assertTrue(excerpt.startswith("…"))
            self.assertEqual([m[:3] for m in back["finder_swatches"]],
                             [[2, excerpt.encode().index(b"0x") + 1, "0x112233"], [3, 1, "rgb(4, 5, 6)"]])

    def test_swatches_respect_private_targets_and_local_opt_out_without_clicks(self):
        setup = self.pty.finder_setup + "\nlet g:watch_finder_colors = 1\nnnoremap <2-LeftMouse> <Nop>"
        with self.pty.editor("frost", setup, lines=["#123456"] * 30):
            private = self.pty.state.parent / ".secret"
            private.write_text("#ff8800\n")
            (private.parent / "alias").symlink_to(private.name)
            self.pty.send(":badd alias\r:SimpleFinderBuffers text\r")
            menu = self.pty.wait(lambda s: s["finder_swatches"])
            self.assertNotIn("单击选字", menu["finder_title"])
            self.pty.send("\x15alias")
            alias = self.pty.wait(lambda s: s["finder_rows"] == ["#ff8800"])
            self.assertFalse(alias["finder_swatches"])
            self.pty.send("\x1b")
            self.pty.wait(lambda s: not s["results"])
            self.pty.send(":let b:jvide_color_preview = 0\r:SimpleFinderBuffers text\r")
            disabled = self.pty.wait(lambda s: s["finder_rows"])
            self.assertFalse(disabled["finder_swatches"])

    def test_bring_neighbor_back_with_marks_then_open_in_new_tab(self):
        for host in HOSTS:
            with self.subTest(host=host), self.pty.editor(host, self.pty.finder_setup) as source:
                for name in ("a.txt", "二.txt"):
                    (self.pty.state.parent / name).write_text(f"{name}\n  中文\n")
                self.pty.send("70G0i改\x1b:badd a.txt\r:badd 二.txt\r:SimpleFinderBuffers .txt\r")
                menu = self.pty.wait(lambda s: s["finder_rows"] and "二.txt" in "".join(s["results"]))
                first = menu["finder_rows"][0]
                self.pty.send("\t")
                marked = self.pty.wait(lambda s: s["line"] == 5 and "*" in s["results"][0])
                self.pty.send(F4 + "[/文\r")
                self.preview("选中 2:6")
                self.pty.send("\x0c")
                picked = self.pty.wait(lambda s: not s["preview"] and "选中 2:6" in s["finder_title"])
                self.assertEqual(picked["line"], 4)
                self.assertTrue(picked["results"][0].startswith("▸*"))
                self.assertEqual(picked["finder_rows"][0], first)
                self.assertTrue(any(m.get("pos1") == [2, 6, 3] for m in picked["finder_marks"]))
                for key in ("peers", "finder_query", "win"):
                    self.assertEqual(picked[key], marked[key], key)
                self.pty.send(F4)
                self.assertEqual(self.preview("2:6")["marked"], "文")
                self.pty.send("\x14")
                tab = self.pty.wait(lambda s: s["name"] == first and not s["popups"])
                self.assertEqual((tab["windows"], tab["line"], tab["col"]), (1, 2, 6))
                self.pty.send("gt")
                back = self.pty.wait(lambda s: s["origin"] == source["origin"])
                self.assertEqual((back["name"], back["line"], back["modified"]), ("text", 70, True))
                self.assertTrue(back["text"].startswith("改"))

    def test_return_in_narrow_terminal_preserves_address_and_scroll(self):
        with self.pty.editor("forge", self.pty.finder_setup):
            # At 60 columns Finder can still reserve 30 cells if the
            # resize lands before it opens. Allow no room for borders.
            self.pty.resize(54)
            self.pty.wait(lambda s: len(s["strip"]) == 54)
            self.pty.send(":SimpleFinderBuffers text:80:1\r")
            menu = self.pty.wait(lambda s: "text:80:1" in s["finder_query"] and not s["finder_pos"])
            self.pty.send(F4 + "/文\rn\x0c")
            picked = self.pty.wait(lambda s: not s["preview"] and "选中 81:11" in "".join(s["results"]))
            self.assertEqual(picked["finder_query"], menu["finder_query"])
            self.pty.resize(96)
            side = self.pty.wait(lambda s: "选中 81:11" in s["finder_title"])
            offset = side["finder_rows"].index(self.pty.source[80])
            self.assertTrue(any(m.get("pos1") == [offset + 1, 11, 3] for m in side["finder_marks"]))
            self.pty.send("\x1b[6~")
            self.pty.wait(lambda s: s["finder_rows"] and s["finder_rows"][0] != side["finder_rows"][0])
            self.pty.send("\r")
            opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
            self.assertEqual((opened["line"], opened["col"]), (81, 11))

    def test_return_rechecks_disk_and_visible_text_before_and_after_selection(self):
        setup = self.pty.finder_setup + "\nlet g:watch_finder_messages = 1\n"
        with self.pty.editor("ember", setup):
            path = self.pty.state.parent / "other"
            path.write_text("first\n  旧文\n")
            stamp = path.stat()
            self.pty.send(":badd other\r:SimpleFinderBuffers other\r")
            original = self.pty.wait(lambda s: "  旧文" in s["finder_rows"])
            path.write_text("first\n  新文\n")
            os.utime(path, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            self.pty.send(F4 + "/新\r")
            self.preview("选中 2:3")
            path.write_text("first\n  旧文\n")
            self.pty.send("\x0c")
            # Keep the conflicting file on disk until Vim has handled
            # Ctrl-L. The preview title itself is unchanged on refusal.
            stale = self.pty.wait(lambda s: "文件内容已变化" in s["finder_messages"])
            self.assertIn("选中 2:3", stale["peek_title"])
            self.assertEqual(stale["results"], original["results"])
            path.write_text("first\n  新文\n")
            os.utime(path, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
            self.pty.send("\x0c")
            picked = self.pty.wait(lambda s: "选中 2:3" in s["finder_title"])
            self.assertIn("  新文", picked["finder_rows"])
            # Vim 9.1 before KeyInputPre cannot click a Finder title.
            # Exercise the same cache invalidation on every supported Vim.
            self.pty.send("\x12")
            reset = self.pty.wait(lambda s: "选中" not in s["finder_title"] and s["results"] == original["results"])
            self.assertEqual(reset["finder_rows"], picked["finder_rows"])
            self.pty.send(F4 + "/新\r\x0c")
            self.pty.wait(lambda s: "选中 2:3" in s["finder_title"])
            path.write_text("first\n  旧文\n")
            self.pty.send("\r")
            unchanged = self.pty.wait(lambda s: "文件已变化" in s["finder_note"])
            self.assertEqual(unchanged["win"], original["win"])
            self.assertNotIn("选中", "".join(unchanged["results"]))

    def test_reset_without_mouse_restores_scroll_and_clears_hidden_pick(self):
        setup = self.pty.finder_setup + "\nnnoremap <2-LeftMouse> <Nop>"
        with self.pty.editor("forge", setup):
            self.pty.resize(140)
            self.pty.wait(lambda s: len(s["strip"]) == 140)
            self.pty.send(":SimpleFinderBuffers text:80:1\r")
            menu = self.pty.wait(lambda s: "80:1" in s["finder_title"])
            self.pty.send("\x1b[6~")
            scrolled = self.pty.wait(lambda s: "^R 复位" in s["finder_title"])
            self.assertNotEqual(scrolled["finder_rows"], menu["finder_rows"])
            self.pty.send("\x12")
            self.pty.wait(lambda s: s["finder_rows"] == menu["finder_rows"])
            self.pty.send(F4 + ":91:11\r\x0c")
            picked = self.pty.wait(lambda s: "选中 91:11" in s["finder_title"])
            self.assertIn("^R 复位", picked["finder_title"])
            self.assertNotIn("点击", picked["finder_title"])
            self.pty.resize(54)
            self.pty.wait(lambda s: not s["finder_pos"] and "选中" in s["results"][0])
            self.pty.send("\x12")
            reset = self.pty.wait(lambda s: "选中" not in s["results"][0])
            self.assertEqual(reset["finder_query"], menu["finder_query"])
            self.pty.send("\r")
            opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
            self.assertEqual((opened["line"], opened["col"]), (80, 1))

    def test_tab_redirect_cannot_replace_or_reposition_the_source(self):
        for target, key in (("text", "\x14"), ("other", "\x0c\x14")):
            setup = self.pty.finder_setup + """
autocmd TabEnter * ++once call add(g:links, win_getid()) | tabprevious
"""
            with self.subTest(target=target), self.pty.editor("anvil", setup) as source:
                self.pty.send(f"70G0i改\x1b:badd other\r:SimpleFinderBuffers {target}\r" + F4)
                self.pty.wait(lambda s: s["preview"])
                self.pty.send("J" + key)
                back = self.pty.wait(lambda s: s["links"] and not s["popups"])
                self.assertEqual((back["origin"], back["name"], back["line"]), (source["origin"], "text", 70))
                self.assertTrue(back["modified"])

    def test_click_return_and_side_reset_after_wide_column_jump(self):
        lines = ["   original"] + ["line"] * 63 + ["x" * 150 + "中文"]
        with self.pty.editor("aether-kitty", self.pty.finder_setup, lines=lines) as source:
            if not source["key_input"]:
                self.skipTest("Preview clicks require KeyInputPre")
            self.pty.resize(140, height=26)
            self.pty.wait(lambda s: len(s["strip"]) == 140)
            self.pty.send(":SimpleFinderBuffers text\r" + F4 + ":65:155\r")
            selected = self.preview("选中 65:154")
            self.assertEqual(selected["marked"], "文")
            self.assertIn("^L 带回", selected["peek_title"])
            pos = selected["peek_panel"]
            x = pos["core_col"] + sum(2 if unicodedata.east_asian_width(c) in "WF" else 1
                                      for c in selected["peek_title"].split("带回")[0])
            self.pty.mouse("down", pos["line"], x + 1)
            self.pty.mouse("up", pos["line"], x + 1)
            side = self.pty.wait(lambda s: "选中 65:154" in s["finder_title"])
            self.assertTrue(side["finder_rows"][-1].startswith("…"))
            self.assertTrue(side["finder_rows"][-1].endswith("中文"))
            self.assertIn("选中 65:154", side["results"][0])
            pos = side["finder_pos"]
            self.pty.mouse("down", pos["line"], pos["core_col"] + 2)
            self.pty.mouse("up", pos["line"], pos["core_col"] + 2)
            reset = self.pty.wait(lambda s: "1:1" in s["finder_title"] and "选中" not in s["results"][0])
            self.assertEqual(reset["finder_rows"][0], lines[0])

    def test_neighbor_keeps_the_original_list_and_opens_in_split(self):
        for key in ("\x16", "\x18"):
            with self.subTest(split=key), self.pty.editor("forge", self.pty.finder_setup) as source:
                for name in ("a.txt", "二.txt"):
                    (self.pty.state.parent / name).write_text(f"{name}\n  中文\n")
                self.pty.send(":badd a.txt\r:badd 二.txt\r:SimpleFinderBuffers .txt\r")
                menu = self.pty.wait(lambda s: s["finder_rows"] and "二.txt" in "".join(s["results"]))
                other = "二.txt" if menu["finder_rows"][0] == "a.txt" else "a.txt"
                self.pty.send(F4)
                self.preview("预览 1/2")
                self.pty.send("]")
                neighbor = self.preview("预览 2/2")
                self.assertIn(other, neighbor["peek_title"])
                self.assertEqual(neighbor["results"], menu["results"])
                self.assertEqual(neighbor["finder_rows"], menu["finder_rows"])
                self.pty.send("J")
                self.preview("2:3")
                self.pty.send(key)
                split = self.pty.wait(lambda s: not s["popups"] and s["windows"] == 2)
                self.assertEqual((split["name"], split["line"], split["col"]), (other, 2, 3))
                self.assertEqual(split["peers"][0][0], source["origin"])

    def test_title_button_and_hidden_side_preview(self):
        with self.pty.editor("ember", self.pty.finder_setup) as source:
            if not source["key_input"]:
                self.skipTest("Preview clicks require KeyInputPre")
            self.pty.resize(140, height=26)
            self.pty.wait(lambda s: len(s["strip"]) == 140)
            self.pty.send(":SimpleFinderFiles :81:8\r")
            menu = self.pty.wait(lambda s: "F4 放大" in s["finder_title"])
            pos = menu["finder_pos"]
            x = pos["core_col"] + sum(2 if unicodedata.east_asian_width(c) in "WF" else 1
                                      for c in menu["finder_title"].rsplit("放大", 1)[0])
            y = pos["line"]
            self.pty.mouse("down", y, x)
            self.pty.mouse("up", y, x + 1)
            self.pty.pump(.12)
            self.assertFalse(json.loads(self.pty.state.read_text())["preview"])
            self.pty.mouse("down", y, x + 3)
            self.pty.mouse("up", y, x + 3)
            self.assertEqual(self.preview("81:8")["marked"], "中")
            self.pty.send("\x1b\x05")
            self.pty.wait(lambda s: not s["popups"] and s["results"])
            self.pty.send(F4)
            self.assertEqual(self.preview("81:8")["popups"], 1)
            self.pty.send("J\r")
            opened = self.pty.wait(lambda s: not s["results"] and not s["popups"])
            self.assertEqual((opened["origin"], opened["line"], opened["col"]), (source["origin"], 82, 1))

    def test_user_mapping_owns_f4(self):
        setup = self.pty.finder_setup + """
nnoremap <silent> <F4> <Cmd>call setreg('z', 'user')<CR>
"""
        with self.pty.editor("frost", setup):
            self.pty.send(":SimpleFinderBuffers text\r" + F4)
            menu = self.pty.wait(lambda s: s["yank"] == "user")
            self.assertNotIn("F4", menu["finder_title"] + menu["finder_note"])
            self.assertFalse(menu["preview"])

    def test_browse_skips_missing_results_with_a_bounded_scan(self):
        with self.pty.editor("anvil", self.pty.finder_setup):
            names = [c + ".txt" for c in "abcdef"]
            for name in names:
                (self.pty.state.parent / name).write_text(name + "\n")
            self.pty.send("".join(f":badd {name}\r" for name in names) + ":SimpleFinderBuffers .txt\r")
            menu = self.pty.wait(lambda s: s["finder_rows"] and s["finder_rows"][0] in names)
            first = menu["finder_rows"][0]
            second = next(n for n in names if n in menu["results"][1])
            self.pty.send(F4)
            self.preview("预览 1/6")
            self.pty.send("[")
            last = self.preview("预览 6/6")
            sixth = next(n for n in names if n in last["peek_title"])
            self.pty.send("]")
            self.preview("预览 1/6")
            (self.pty.state.parent / second).unlink()
            self.pty.send("]")
            self.preview("预览 3/6")
            self.pty.send("[")
            self.preview("预览 1/6")
            for name in set(names) - {first, second, sixth}:
                (self.pty.state.parent / name).unlink()
            self.pty.send("]")
            self.pty.pump(.15)
            stayed = json.loads(self.pty.state.read_text())
            self.assertIn("预览 1/6", stayed["peek_title"])
            self.pty.send("[")
            self.preview("预览 6/6")
            self.pty.send("\x1b")
            back = self.pty.wait(lambda s: not s["preview"] and s["results"])
            for key in ("finder_rows", "results", "win", "line", "col", "finder_query"):
                self.assertEqual(menu[key], back[key])

    def test_enter_does_not_create_a_deleted_file(self):
        with self.pty.editor("anvil", self.pty.finder_setup):
            self.pty.send(":badd other\r:SimpleFinderBuffers other\r")
            menu = self.pty.wait(lambda s: s["finder_rows"] == ["peer"])
            self.pty.send(F4)
            self.preview("other 1:1")
            (self.pty.state.parent / "other").unlink()
            self.pty.send("\r")
            back = self.pty.wait(lambda s: not s["preview"])
            for field in ("win", "finder_query", "results", "peers"):
                self.assertEqual(back[field], menu[field], field)

    def test_restricted_path_and_reused_panel(self):
        with self.pty.editor("frost", self.pty.finder_setup):
            (self.pty.state.parent / "demo.pem").write_text("sample\n")
            self.pty.send(":badd demo.pem\r:SimpleFinderBuffers demo\r")
            self.pty.wait(lambda s: "demo" in s["finder_query"])
            self.pty.send(F4)
            self.pty.pump(.15)
            self.assertFalse(json.loads(self.pty.state.read_text())["preview"])
            self.pty.send("\x1b")
            self.pty.wait(lambda s: not s["results"])
            self.pty.send(":SimpleFinderBuffers text\r" + F4)
            self.preview("text 1:1")


if __name__ == "__main__":
    unittest.main()
