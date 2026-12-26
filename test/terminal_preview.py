#!/usr/bin/env python3
"""Select a destination inside a read-only preview using terminal Vim."""

import unicodedata
import unittest

import terminal_drag


class Preview(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()

    def open_history(self, edit=False):
        self.pty.send(":badd other\r80G07l bd")
        self.pty.wait(lambda s: s["name"] == "other" and s["history"] == 1)
        if edit:
            self.pty.send("A draft\x1b")
            self.pty.wait(lambda s: s["mode"] == "n" and s["modified"])
        self.pty.send(" bhtex\x0c")
        return self.pty.wait(lambda s: "80:8" in s.get("peek_title", ""))

    def click(self, preview, line, cell, count=1):
        frame = preview["peek_panel"]
        row = frame["core_line"] + line - preview["peek_top"]
        col = frame["core_col"] + cell
        for _ in range(count):
            self.pty.mouse("down", row, col)
            self.pty.mouse("up", row, col)

    def title_click(self, state, label, offset=0):
        title = state["peek_title"]
        self.assertIn(label, title)
        frame = state["peek_panel"]
        x = frame["col"] + 1 + offset + sum(
            2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in title.split(label)[0])
        self.pty.mouse("down", frame["line"], x)
        self.pty.mouse("up", frame["line"], x)

    def test_preview_search_finds_literal_text_and_opens_only_on_confirmation(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[79] += " Item[0] + item[0]"
        lines[80] = "  中ITEM[0]"
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.pty.file_setup, lines=lines):
                source = self.open_history(edit=True)
                self.pty.send("/item[0]")
                first = self.pty.wait(lambda s: "1/3" in s.get("peek_title", "") and s.get("marked") == "Item[0]")
                self.assertIn("80:15", first["peek_title"])
                self.pty.send("\rn")
                self.pty.wait(lambda s: "选中 80:25" in s.get("peek_title", "") and s.get("marked") == "item[0]")
                self.pty.send("nnN")
                third = self.pty.wait(lambda s: "选中 81:6" in s.get("peek_title", "") and s.get("marked") == "ITEM[0]")
                self.pty.send("/Missing\r")
                failed = self.pty.wait(lambda s: "无匹配" in s.get("peek_title", ""))
                self.assertEqual(failed["marked"], "")
                self.assertNotIn("Enter", failed["peek_title"])
                self.pty.send("\x1b")
                restored = self.pty.wait(lambda s: s.get("peek_title") == third["peek_title"])
                for key in ("line", "col", "windows", "name", "origin", "modified", "text", "history"):
                    self.assertEqual(restored[key], source[key], key)
                self.assertEqual(restored["preview"], third["preview"])
                self.pty.send("\x16")
                opened = self.pty.wait(lambda s: s["name"] == "text" and s["windows"] == 2 and not s["popups"])
                self.assertEqual((opened["line"], opened["col"], opened["history"]), (81, 6, 0))

    def test_search_title_caret_history_help_and_cancel(self):
        with self.pty.editor("forge", self.pty.file_setup):
            self.open_history()
            self.pty.resize(116)
            ready = self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == 104)
            self.title_click(ready, "/ 查找", 3)
            self.pty.wait(lambda s: "/▏" in s.get("peek_title", ""))
            self.pty.send("中错文")
            failed = self.pty.wait(lambda s: "无匹配" in s.get("peek_title", ""))
            self.title_click(failed, "中错文", 1)
            self.pty.wait(lambda s: "中▏错文" in s.get("peek_title", ""))
            self.pty.send("\x1b[3~")
            found = self.pty.wait(lambda s: s.get("marked") == "中文" and "80/200" in s.get("peek_title", ""))
            self.assertIn("text", found["peek_title"])
            self.title_click(found, "↓ 下一处", 3)
            following = self.pty.wait(lambda s: "81/200" in s.get("peek_title", ""))
            self.pty.send("\x07")
            self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
            self.pty.send("\x1b")
            back = self.pty.wait(lambda s: s.get("peek_title") == following["peek_title"])
            self.title_click(back, "Enter 选中", 7)
            accepted = self.pty.wait(lambda s: "选中 81:8" in s.get("peek_title", ""))
            self.pty.send("/draft\x12")
            self.pty.wait(lambda s: "/中文▏" in s.get("peek_title", ""))
            self.pty.send("\x19")
            draft = self.pty.wait(lambda s: "/draft▏" in s.get("peek_title", ""))
            self.title_click(draft, "Esc 返回", 5)
            self.pty.wait(lambda s: s.get("peek_title") == accepted["peek_title"])
            self.pty.send(".")
            self.pty.wait(lambda s: s["peek_title"] == ready["peek_title"])

    def test_click_word_search_on_chinese_mark_and_recall_query(self):
        lines = [f"{i:03d} // 中文" for i in range(1, 101)]
        with self.pty.editor("aether-kitty", self.pty.file_setup, lines=lines):
            self.open_history()
            self.pty.resize(116)
            ready = self.pty.wait(lambda s: "* 取词" in s.get("peek_title", ""))
            self.title_click(ready, "* 取词", 3)
            following = self.pty.wait(lambda s: s.get("marked") == "中文" and "81/100" in s["peek_title"])
            self.assertIn("选中 81:8", following["peek_title"])
            self.pty.send("#")
            self.pty.wait(lambda s: "选中 80:8" in s.get("peek_title", "") and s.get("marked") == "中文")
            self.pty.send("./\x12")
            self.pty.wait(lambda s: "/中文▏" in s.get("peek_title", ""))
            self.pty.send("\x1b")
            self.pty.wait(lambda s: s.get("peek_title") == ready["peek_title"])

    def double_click_title(self, before, label, after, prefix="peek_"):
        def cell(state, field, key):
            title = state[field + "title"]
            self.assertIn(key, title)
            return state[field + "panel"]["col"] + 1 + sum(
                2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in title.split(key)[0])

        start = cell(before, prefix, label)
        opened = cell(after, "peek_", "Enter 打开")
        x = max(start, opened)
        self.assertLess(x, start + sum(2 if ord(c) > 127 else 1 for c in label))
        self.assertLess(x, opened + 10)
        y = before[prefix + "panel"]["line"]
        self.assertEqual(y, after["peek_panel"]["line"])
        for _ in range(2):
            self.pty.mouse("down", y, x)
            self.pty.mouse("up", y, x)
        self.pty.pump(.15)
        back = self.pty.wait(lambda s: s.get("peek_title") == after["peek_title"])
        self.assertEqual((back["name"], back["history"]), ("other", 1))

    def test_click_exact_byte_scroll_and_open_in_split(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.pty.file_setup):
                original = self.open_history(edit=True)
                # Gutter "  081 │ " plus "081 aaa中" and the right half of 文.
                self.click(original, 81, 8 + 7 + 2 + 1)
                picked = self.pty.wait(lambda s: "选中 81:11" in s.get("peek_title", ""))
                self.assertEqual(picked["marked"], "文")
                self.pty.send("j")
                lower = self.pty.wait(lambda s: s.get("peek_top") == original["peek_top"] + 1)
                self.assertIn("81:11", lower["peek_title"])
                for key in ("origin", "windows", "top", "line", "col", "name", "history", "text", "modified"):
                    self.assertEqual(lower[key], original[key], key)
                self.pty.send("\x16")
                opened = self.pty.wait(lambda s: s["windows"] == 2 and not s["popups"])
                self.assertEqual((opened["name"], opened["line"], opened["col"], opened["history"]),
                                 ("text", 81, 11, 0))
                self.pty.send("\x17w")
                old = self.pty.wait(lambda s: s["origin"] == original["origin"])
                self.assertEqual((old["text"], old["modified"]), ("peer draft", 1))

    def test_double_click_opens_with_tab_and_combining_marks(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[80] = "\t中e\u0301文"
        with self.pty.editor("forge", self.pty.file_setup, lines=lines):
            original = self.open_history()
            self.click(original, 81, 8 + 2 + 2, count=2)
            opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
            self.assertEqual((opened["line"], opened["col"], opened["history"]), (81, 5, 0))

    def test_gutter_steps_reset_and_cancel_keep_history(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[81] = "  中e\u0301文"
        with self.pty.editor("ember", self.pty.file_setup, lines=lines):
            original = self.open_history()
            self.click(original, 82, 3)
            self.pty.wait(lambda s: "82:3" in s.get("peek_title", "") and s.get("marked") == "中")
            self.pty.send("\t")
            self.pty.wait(lambda s: s.get("marked") == "e\u0301")
            self.pty.send("\t")
            self.pty.wait(lambda s: "82:9" in s.get("peek_title", "") and s.get("marked") == "文")
            self.pty.send("J")
            self.pty.wait(lambda s: "83:1" in s.get("peek_title", ""))
            self.pty.send(".")
            restored = self.pty.wait(lambda s: s.get("peek_title") == original["peek_title"])
            self.assertEqual(restored["marked"], "中")
            self.pty.send("K\x1b")
            listing = self.pty.wait(lambda s: not s["preview"] and s["closed"])
            self.assertIn("tex", listing["title"])
            self.assertEqual(listing["history"], 1)
            self.pty.send("\r")
            self.pty.wait(lambda s: s["name"] == "text" and s["line"] == 80 and s["col"] == 8)

    def test_double_click_cannot_activate_open_after_title_reflow(self):
        for key, marker, label in (("J", "选中 81:1", ". 原位"), ("\x07", "按键", "Esc 返回")):
            with self.subTest(button=label), self.pty.editor("anvil", self.pty.file_setup):
                original = self.open_history()
                self.pty.send(key)
                picked = self.pty.wait(lambda s: marker in s.get("peek_title", ""))
                # At 80 columns part of each label becomes an open button.
                self.double_click_title(picked, label, original)

    def test_double_click_on_history_preview_cannot_open_the_file(self):
        with self.pty.editor("forge", self.pty.file_setup, lines=["one line"]):
            self.pty.send(":badd other\r bd")
            self.pty.wait(lambda s: s["name"] == "other" and s["history"] == 1)
            self.pty.send(" bh")
            self.pty.wait(lambda s: s["closed"])
            self.pty.resize(50)
            menu = self.pty.wait(lambda s: s.get("panel", {}).get("core_width") == 45)
            self.pty.send("\x0c")
            peek = self.pty.wait(lambda s: s["preview"])
            self.pty.send("\x0c")
            self.pty.wait(lambda s: s["closed"] and not s["preview"])
            self.double_click_title(menu, "Ctrl-L 预览", peek, prefix="")

    def test_stale_destination_preserves_source_and_history(self):
        with self.pty.editor("frost", self.pty.file_setup):
            original = self.open_history()
            self.pty.send("J")
            self.pty.wait(lambda s: "81:1" in s.get("peek_title", ""))
            (self.pty.state.parent / "text").write_text("changed on disk\n")
            self.pty.send("\r")
            back = self.pty.wait(lambda s: not s["preview"] and s["closed"])
            for key in ("history", "origin", "name", "line", "col", "text", "windows"):
                self.assertEqual(back[key], original[key], key)
            self.pty.send("\x0c")
            self.pty.wait(lambda s: any("changed on disk" in row for row in s["preview"]))

    def test_open_hook_changing_other_lines_invalidates_search_destination(self):
        setup = self.pty.file_setup + """
autocmd BufEnter text if filereadable('armed') | call setline(1, 'new header') | endif
"""
        with self.pty.editor("anvil", setup):
            self.open_history()
            self.pty.send("/081\r")
            self.pty.wait(lambda s: "选中 81:1" in s.get("peek_title", ""))
            (self.pty.state.parent / "armed").touch()
            self.pty.send("\r")
            changed = self.pty.wait(lambda s: s["name"] == "text" and s["modified"] and not s["popups"])
            self.assertEqual((changed["line"], changed["col"]), (80, 8))

    def test_padding_and_clipped_cells_cannot_confirm_a_selection(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[80] = "界" * 96
        with self.pty.editor("anvil", self.pty.file_setup, lines=lines):
            original = self.open_history()
            self.click(original, 80, 50, count=2)
            self.pty.pump(.15)
            self.pty.wait(lambda s: s.get("peek_title") == original["peek_title"])
            self.click(original, 81, 8 + 9)
            picked = self.pty.wait(lambda s: "选中 81:13" in s.get("peek_title", ""))
            for width in (40, 26):
                self.pty.resize(width)
                picked = self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == width - 8)
                self.assertIn("81:13", picked["peek_title"])
                self.assertEqual(picked["marked"], "界")
            self.assertIn("…", picked["preview"][81 - picked["peek_top"]])
            # At 26 columns the focused row begins with a clipped prefix.
            self.click(picked, 81, 8, count=2)
            self.pty.pump(.15)
            self.pty.wait(lambda s: s.get("peek_title") == picked["peek_title"])
            self.pty.send("\x18")
            self.pty.wait(lambda s: s["windows"] == 2 and s["line"] == 81 and s["col"] == 13)


if __name__ == "__main__":
    unittest.main()
