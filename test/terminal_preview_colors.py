#!/usr/bin/env python3
"""Follow a color from a read-only preview into the editor in a real Vim PTY."""

import unicodedata
import unittest

import terminal_preview


class PreviewColors(unittest.TestCase):
    def setUp(self):
        self.preview = terminal_preview.Preview()
        self.preview.setUp()
        self.pty = self.preview.pty
        self.setup = self.pty.file_setup + "\nlet g:watch_preview_colors = 1\n"
        self.lines = ["plain"] * 100
        self.lines[79:83] = ["080 aaa中文", '    "待付款": "#fbbf24",',
                             '    "已发货": "rgb(167, 139, 250)",', "\t浅色 = 0x80AABBCC"]

    def title(self, text):
        return self.pty.wait(lambda s: text in s.get("peek_title", ""))

    def resize(self, width):
        # Watch can sample the popup inside VimResized before the terminal
        # finishes redrawing. Wait for the new layout on subsequent ticks.
        self.pty.resize(width)
        target = min(104, width - 8)
        frame = self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == target)
        return self.pty.wait(lambda s: s["seq"] >= frame["seq"] + 2 and s["mode"] == "n"
                             and s.get("peek_panel", {}).get("core_width") == target)

    def test_preview_copy_without_loading_then_edit_and_undo_in_each_host(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.setup, lines=self.lines):
                self.preview.open_history()
                start = self.resize(116)
                self.assertEqual(start["swatches"], ["#fbbf24", "rgb(167, 139, 250)", "0x80AABBCC"])
                self.assertFalse(start["loaded"])
                row = start["preview"][81 - start["peek_top"]]
                cell = sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in row.split("#")[0])
                self.preview.click(start, 81, cell + 3)
                at = self.title("颜色 81:22 #fbbf24")
                self.assertEqual(at["marked"], "b")
                self.preview.title_click(at, "下一处")
                self.title("82:19 rgb(167, 139, 250)")
                self.pty.send("C")
                first = self.title("81:19 #fbbf24")
                self.preview.title_click(first, "格式")
                formatted = self.title("81:19 0xfbbf24")
                self.preview.title_click(formatted, "复制", motion=(0,))
                copied = self.title("已复制 81:19 0xfbbf24")
                self.assertEqual(copied["copied"], "0xfbbf24")
                self.assertFalse(copied["loaded"] or copied["modified"])
                self.assertEqual(copied["preview"], first["preview"])
                self.preview.title_click(copied, "调色")
                opened = self.pty.wait(lambda s: "#fbbf24" in "".join(s["picker"]))
                self.assertEqual((opened["name"], opened["line"], opened["col"]), ("text", 81, 19))
                self.assertFalse(opened["modified"])
                self.pty.send("l")
                trial = self.pty.wait(lambda s: "#fcbf24" in "".join(s["picker"]))
                self.assertFalse(trial["modified"])
                self.pty.send("\r")
                edited = self.pty.wait(lambda s: s["modified"] and not s["popups"])
                self.assertEqual(edited["text"], self.lines[80].replace("#fbbf24", "#fcbf24"))
                self.pty.send("u")
                restored = self.pty.wait(lambda s: not s["modified"])
                self.assertEqual(restored["text"], self.lines[80])

    def test_wrap_repeated_values_and_restore_format_after_cancelled_search(self):
        self.lines[80:83] = ["#abc #abc", "x#abc #12345 #abcxyz", "\t浅色 = 0x80AABBCC"]
        with self.pty.editor("forge", self.setup, lines=self.lines):
            self.preview.open_history()
            self.pty.send("c")
            first = self.title("81:1 #abc")
            self.assertEqual(first["swatches"], ["#abc", "#abc", "0x80AABBCC"])
            self.pty.send("c")
            self.title("81:6 #abc")
            self.pty.send("c")
            self.title("83:11 0x80AABBCC")
            self.pty.send("F")
            value = self.title("83:11 #aabbcc80")
            self.pty.send("/cCefFy")
            self.title("/cCefFy")
            self.pty.send("\x1b")
            self.title(value["peek_title"])
            self.pty.send("fy")
            self.assertEqual(self.title("已复制 83:11 0x80AABBCC")["copied"], "0x80AABBCC")
            self.pty.send("c")
            self.title("81:1 #abc")
            self.pty.send("C")
            self.title("83:11 0x80AABBCC")
            self.pty.send("e")
            self.pty.wait(lambda s: "0x80AABBCC" in "".join(s["picker"]))
            self.pty.send("H\x1b")
            cancelled = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual(cancelled["text"], self.lines[82])
            self.assertFalse(cancelled["modified"])

    def test_sparse_preview_finds_offscreen_colors_and_cancels_on_new_input(self):
        lines = ["invalid rgba(1 2 3 / x)"] * 20000
        lines[79] = "080 aaa中文"
        lines[-1] = "tail #abc"
        with self.pty.editor("anvil", self.setup, lines=lines):
            self.preview.open_history()
            self.pty.send("c/aaa")
            query = self.title("/aaa")
            self.pty.wait(lambda s: s["seq"] >= query["seq"] + 6 and "/aaa" in s.get("peek_title", ""))
            self.pty.send("\x1bc")
            at = self.title("20000:6 #abc")
            self.assertEqual(at["marked"], "#")
            self.assertFalse(at["loaded"])
            self.pty.send("C:80:8\r")
            self.title("选中 80:8")
            self.pty.send("C")
            self.title("20000:6 #abc")

    def test_stale_preview_cannot_edit_a_different_color(self):
        with self.pty.editor("ember", self.setup, lines=self.lines):
            self.preview.open_history()
            self.pty.send("c")
            self.title("81:19 #fbbf24")
            self.lines[80] = self.lines[80].replace("#fbbf24", "#1abc9c")
            (self.pty.state.parent / "text").write_text("\n".join(self.lines) + "\n")
            self.pty.send("e")
            back = self.pty.wait(lambda s: not s["preview"])
            self.assertFalse(back["picker"] or back["loaded"])
            self.assertEqual(back["name"], "other")

    def test_clipped_css_copies_full_original_and_small_terminal_keeps_preview(self):
        css = "rgba(56,\t 189, 248, 0.500)"
        self.lines[80] = "accent = " + css
        with self.pty.editor("frost", self.setup, lines=self.lines):
            self.preview.open_history()
            self.pty.send("c")
            self.title("颜色 81:10 rgba")
            self.resize(36)
            self.pty.send("ey")
            copied = self.title("已复制")
            self.assertIn("…", copied["peek_title"])
            self.assertEqual(copied["copied"], css)
            self.assertFalse(copied["picker"] or copied["loaded"])
            wide = self.resize(96)
            self.assertIn("已复制 81:10 rgba", wide["peek_title"])
            self.pty.send("\r")
            opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
            self.assertEqual((opened["line"], opened["col"]), (81, 10))

    def test_open_hook_cannot_reinterpret_eight_digit_literal(self):
        setup = self.setup + "autocmd VimEnter * autocmd BufReadPost text let g:jvide_color_0x_order = 'rgba'\n"
        with self.pty.editor("forge", setup, lines=self.lines):
            self.preview.open_history()
            self.pty.send("CF")
            self.title("83:11 #aabbcc80")
            self.pty.send("e")
            opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
            self.assertFalse(opened["picker"] or opened["modified"])
            self.assertEqual(opened["text"], self.lines[82])

    def test_disabled_and_oversize_lines_do_not_offer_color_actions(self):
        for disabled in (True, False):
            setup = self.setup + ("let g:jvide_color_preview = 0\n" if disabled else "")
            lines = self.lines[:80] + ["#abc " + "x" * 8192 if not disabled else "#abc"]
            with self.subTest(disabled=disabled), self.pty.editor("frost", setup, lines=lines):
                start = self.preview.open_history()
                self.assertNotIn("c 颜色", start["peek_title"])
                self.assertEqual(start["swatches"], [])
                self.pty.send("cC:81:1\rfe/")
                query = self.title("查找")
                self.assertFalse(query["picker"] or query["loaded"] or query["swatches"])


if __name__ == "__main__":
    unittest.main()
