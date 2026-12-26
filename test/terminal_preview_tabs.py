#!/usr/bin/env python3
"""Exercise independent tab views from closed files and the terminal tree."""

import unittest

import terminal_drag
import terminal_tree_preview


# Report the actual tab number and count via the existing PTY observer.
TRACK = r"""
set tabpagemax=1
autocmd TabEnter * call setreg('z', tabpagenr() .. '/' .. tabpagenr('$'))
"""


class PreviewTabs(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()

    def new_tab(self, name, line, col):
        self.pty.send("\x14")
        opened = self.pty.wait(lambda s: s["yank"] == "2/2" and not s["popups"] and s["name"] == name)
        self.assertEqual((opened["line"], opened["col"], opened["windows"]), (line, col, 1))
        return opened

    def test_closed_file_tab_preserves_two_dirty_splits(self):
        for preview in (False, True):
            with self.subTest(preview=preview), self.pty.editor("forge", self.pty.file_setup + TRACK):
                self.pty.send(":badd other\r80G07l bd")
                self.pty.wait(lambda s: s["history"] == 1 and s["name"] == "other")
                self.pty.send(":call setline(1, 'peer draft')\r:vsplit text\r101G"
                              ":call setline(101, getline(101) .. ' local')\r")
                dirty = self.pty.wait(lambda s: s["mode"] == "n" and s["text"].endswith(" local"))
                self.pty.send("\x17w")
                source = self.pty.wait(lambda s: s["name"] == "other" and s["modified"])
                self.pty.send(" bhtex")
                self.pty.wait(lambda s: "tex" in s.get("title", ""))
                if preview:
                    self.pty.send("\x0c/文\rn")
                    self.pty.wait(lambda s: "选中 81:11" in s.get("peek_title", ""))
                opened = self.new_tab("text", 81 if preview else 80, 11 if preview else 8)
                self.assertEqual((opened["history"], opened["modified"]), (0, True))
                self.pty.send(":tabclose\r")
                back = self.pty.wait(lambda s: s["origin"] == source["origin"])
                self.assertEqual((back["windows"], back["popups"]), (2, 0))
                for key in ("top", "line", "col", "modified", "text", "peers"):
                    self.assertEqual(source[key], back[key], key)
                self.pty.send("\x17w")
                other = self.pty.wait(lambda s: s["origin"] == dirty["origin"])
                for key in ("top", "line", "col", "modified", "text"):
                    self.assertEqual(dirty[key], other[key], key)

    def test_redirected_tab_cannot_rewind_dirty_editor_or_spend_history(self):
        with self.pty.editor("ember", self.pty.file_setup + TRACK):
            self.pty.send(":badd other\r80G07l bd")
            self.pty.wait(lambda s: s["name"] == "other" and s["history"] == 1)
            self.pty.send(":edit text\r60G:call setline(60, 'local')\r"
                          ":autocmd TabEnter * ++once tabprevious\r")
            source = self.pty.wait(lambda s: s["text"] == "local" and s["mode"] == "n")
            self.pty.send(" bhtex\x0c")
            self.pty.wait(lambda s: "80:8" in s.get("peek_title", ""))
            self.pty.send("\x14")
            back = self.pty.wait(lambda s: s["closed"] and not s["preview"] and s["yank"] == "2/2")
            for key in ("origin", "line", "col", "text", "modified", "history"):
                self.assertEqual(back[key], source[key], key)
            self.pty.send("\x1b:call setreg('z', 'tabs ' .. tabpagenr('$'))\r")
            self.pty.wait(lambda s: s["yank"] == "tabs 1" and not s["popups"])

    def test_missing_file_keeps_filtered_history(self):
        with self.pty.editor("frost", self.pty.file_setup + TRACK):
            self.pty.send(":badd other\r bd")
            self.pty.wait(lambda s: s["name"] == "other" and s["history"] == 1)
            self.pty.send(" bhtex")
            menu = self.pty.wait(lambda s: "tex" in s.get("title", ""))
            (self.pty.state.parent / "text").unlink()
            self.pty.send("\x14\x15")
            kept = self.pty.wait(lambda s: s["closed"] and "tex" not in s.get("title", ""))
            for key in ("origin", "windows", "name", "selected", "history", "closed", "yank"):
                self.assertEqual(kept[key], menu[key], key)

    def test_browse_tree_and_open_match_in_tab_on_all_hosts(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, terminal_tree_preview.SETUP + TRACK):
                self.pty.send(":edit src/cart.txt\r2GA draft\x1b:SimpleTree\r")
                tree = self.pty.wait(lambda s: s["name"] == "SimpleTree" and "cart.txt" in s["text"])
                self.pty.send("P]/item\rn")
                self.pty.wait(lambda s: "checkout.txt" in s["text"] and "选中 3:1" in s.get("peek_title", ""))
                opened = self.new_tab("checkout.txt", 3, 1)
                # Trigger Render after changing tabs. It must not put a
                # new tree in front of the editor in the current tab.
                self.pty.send(":call simpletree#Refresh() | call setreg('z', 'rendered')\r")
                settled = self.pty.wait(lambda s: s["yank"] == "rendered")
                for key in ("origin", "windows", "name", "line", "col"):
                    self.assertEqual(settled[key], opened[key], key)
                self.pty.send(":tabclose\r")
                back = self.pty.wait(lambda s: s["origin"] == tree["origin"])
                self.assertIn("checkout.txt", back["text"])
                self.assertEqual(back["peers"], tree["peers"])
                self.assertEqual(back["popups"], 0)
                self.pty.send("q")
                draft = self.pty.wait(lambda s: s["name"] == "cart.txt")
                self.assertEqual((draft["line"], draft["text"], draft["modified"]), (2, "item 1 draft", True))


if __name__ == "__main__":
    unittest.main()
