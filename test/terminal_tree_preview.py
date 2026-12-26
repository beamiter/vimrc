#!/usr/bin/env python3
"""Exercise tree-owned previews in terminal Vim with the real JVide daemon."""

import unicodedata
import unittest

import terminal_drag


SETUP = r"""
execute 'set runtimepath^=' .. fnameescape(g:vimrc_root .. '/runtime')
let g:watch_status_links = 1
let g:jvide_daemon_path = g:vimrc_root .. '/target/release/jvide-daemon'
if !executable(g:jvide_daemon_path)
  let g:jvide_daemon_path = g:vimrc_root .. '/target/debug/jvide-daemon'
endif
let g:simpletree_daemon_path = g:jvide_daemon_path
let g:simpletree_terminal_ui = 1
let g:simpletree_persist_width = 0
runtime plugin/simpletree.vim
call mkdir('src/nested', 'p')
call writefile(['nested'], 'src/nested/other.txt')
call writefile(['cart', 'item 1', 'item 2'], 'src/cart.txt')
call writefile(['private'], 'src/cash.pem')
call writefile(['checkout', 'Item A', 'Item B', 'Item C'], 'src/checkout.txt')
"""


class TreePreview(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()

    def open_tree(self):
        self.pty.send(":edit src/cart.txt\r2G02l")
        source = self.pty.wait(lambda s: s["name"] == "cart.txt" and s["col"] == 3)
        self.pty.send(":SimpleTree\r")
        tree = self.pty.wait(lambda s: s["name"] == "SimpleTree" and "cart.txt" in s["text"])
        self.assertEqual(tree["windows"], 2)
        self.assertEqual(tree["peers"][0][0], source["origin"])
        self.assertEqual(tree["peers"][0][-1], [2, 3])
        return tree

    def expect(self, name, title):
        state = self.pty.wait(lambda s: name in s["text"] and title in s.get("peek_title", ""))
        self.assertEqual((state["name"], state["windows"], state["popups"]), ("SimpleTree", 2, 1))
        self.assertEqual(state["peers"][0][-1], [2, 3])
        return state

    def test_switch_keeps_search_and_returns_to_last_tree_row(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, SETUP):
                tree = self.open_tree()
                self.pty.send("P")
                self.expect("cart.txt", "1/2")
                self.pty.send("]")
                self.expect("checkout.txt", "2/2")
                self.pty.send("/item\rn")
                found = self.expect("checkout.txt", "选中 3:1")
                self.assertEqual(found["marked"], "Item")
                self.pty.send("[")
                self.expect("cart.txt", "选中 2:1")
                self.pty.send("]")
                restored = self.expect("checkout.txt", "选中 3:1")
                self.assertEqual(restored["peek_title"], found["peek_title"])
                self.pty.send("\x1b")
                back = self.pty.wait(lambda s: not s["popups"])
                self.assertIn("checkout.txt", back["text"])
                for field in ("origin", "windows", "peers"):
                    self.assertEqual(back[field], tree[field], field)

    def test_title_skips_binary_and_opens_only_selected_neighbor(self):
        with self.pty.editor("anvil", SETUP):
            (self.pty.state.parent / "src" / "cast.bin").write_bytes(b"\x00binary")
            tree = self.open_tree()
            self.pty.send("P")
            first = self.expect("cart.txt", "1/3")
            frame = first["peek_panel"]
            title = first["peek_title"]
            self.assertIn("下个", title)
            x = frame["col"] + 1 + sum(2 if unicodedata.east_asian_width(c) in "WF" else 1
                                       for c in title.split("下个")[0])
            self.pty.mouse("down", frame["line"], x)
            self.pty.mouse("up", frame["line"], x)
            self.expect("checkout.txt", "3/3")
            self.pty.send("J\r")
            opened = self.pty.wait(lambda s: not s["popups"] and s["name"] == "checkout.txt")
            self.assertEqual((opened["origin"], opened["line"], opened["col"]), (tree["peers"][0][0], 2, 1))


if __name__ == "__main__":
    unittest.main()
