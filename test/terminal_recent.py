#!/usr/bin/env python3
"""Browse multiple recently closed files in the real terminal Vim popups."""

import unicodedata
import unittest

import terminal_drag


class Recent(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()

    def history(self, earlier="旧.txt", old="first\n  中文\n", new="recent\n[context]\nabc123\n"):
        """The two .txt files are separated by an unrelated history item."""
        files = [(earlier, old, "2G03l"),
                 ("skip.log", "unrelated\n", ""), ("new.txt", new, "3G02l")]
        for at, (name, text, motion) in enumerate(files, 1):
            (self.pty.state.parent / name).write_text(text)
            self.pty.send(f":edit {name}\r{motion} bd")
            self.pty.wait(lambda s: s["name"] == "text" and s["history"] == at)
        self.pty.send(" bh.txt\x0c")
        return self.peek(1)

    def peek(self, at):
        state = self.pty.wait(lambda s: f"预览 {at}/2" in s.get("peek_title", ""))
        self.assertEqual((state["selected"], len(state["closed"]), state["popups"]), (at, 2, 2))
        self.assertIn(".txt", state["title"])
        self.assertNotIn("skip.log", "".join(state["closed"]))
        return state

    def title(self, state, label, preview=False, count=1, drag=False):
        prefix = "peek_" if preview else ""
        panel = state[prefix + "panel"]
        title = state[prefix + "title"]
        self.assertIn(label, title)
        x = panel["col"] + 1 + sum(2 if unicodedata.east_asian_width(c) in "WF" else 1
                                  for c in title.split(label)[0])
        y = panel["line"]
        for _ in range(count):
            self.pty.mouse("down", y, x)
            if drag:
                self.pty.mouse("drag", y + 1, x)
            self.pty.mouse("up", y + int(drag), x)

    def test_browse_filtered_history_and_open_only_chosen_record(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.pty.file_setup):
                first = self.history()
                self.assertIn("new.txt 3:3", first["peek_title"])
                self.pty.send("]")
                next_file = self.peek(2)
                self.assertIn("旧.txt 2:6", next_file["peek_title"])
                self.assertEqual(next_file["marked"], "文")
                for key in ("name", "text", "top", "origin", "windows", "line", "col", "modified", "history"):
                    self.assertEqual(next_file[key], first[key], key)
                self.pty.send("]")  # wrap at the end of the filtered list
                self.peek(1)
                self.pty.send("[")
                self.peek(2)
                self.pty.send("\x1b")
                menu = self.pty.wait(lambda s: s["closed"] and not s["preview"])
                self.assertEqual((menu["selected"], menu["title"]), (2, next_file["title"]))
                self.pty.send("\x0c\x0c\x0c")
                self.peek(2)
                self.pty.send("\r")
                actual = self.pty.wait(lambda s: not s["popups"] and s["name"] == "旧.txt")
                self.assertEqual((actual["line"], actual["col"], actual["history"]), (2, 6, 2))
                self.pty.send(" bh")
                remaining = self.pty.wait(lambda s: len(s["closed"]) == 2)
                self.assertIn("new.txt", remaining["closed"][0])
                self.assertIn("skip.log", remaining["closed"][1])

    def test_brackets_are_literal_during_find_and_browse_after_confirm(self):
        with self.pty.editor("frost", self.pty.file_setup):
            first = self.history()
            self.pty.send("/[context]")
            found = self.pty.wait(lambda s: s.get("marked") == "[context]")
            self.assertEqual((found["selected"], found["title"]), (1, first["title"]))
            self.pty.send("\r]")
            second = self.peek(2)
            self.assertIn("/[context]", second["peek_title"])
            self.assertIn("无匹配", second["peek_title"])
            self.assertNotIn("打开", second["peek_title"])
            self.assertEqual(second["marked"], "")
            self.pty.send("\r\x16\x18\x14[")  # no target to open, even in a split or tab
            back = self.pty.wait(lambda s: s.get("marked") == "[context]" and "选中 2:1" in s["peek_title"])
            self.assertEqual((back["windows"], back["history"], back["origin"]),
                             (first["windows"], 3, first["origin"]))
            self.pty.send(".")
            self.assertEqual(self.peek(1)["peek_title"], first["peek_title"])

    def test_word_search_restores_match_and_scroll_and_shares_local_history(self):
        with self.pty.editor("anvil", self.pty.file_setup):
            self.history(old="first\n  中文 item\n", new="a\nb\nitem\n" + "line\n" * 30 + "Item\n" + "end\n" * 20)
            self.pty.send("*")
            hit = self.pty.wait(lambda s: s.get("marked") == "Item" and "选中 34:1" in s["peek_title"])
            self.assertIn("2/2", hit["peek_title"])
            self.pty.send("jj")
            scrolled = self.pty.wait(lambda s: s.get("peek_top") == hit["peek_top"] + 2)
            self.pty.send("]")
            other = self.pty.wait(lambda s: s.get("marked") == "item" and "选中 2:10" in s["peek_title"])
            self.assertEqual(other["selected"], 2)
            self.pty.send("./\x12")
            self.pty.wait(lambda s: "/item" in s.get("peek_title", "") and "查找" in s["peek_title"])
            self.pty.send("\r[")
            back = self.pty.wait(lambda s: s.get("marked") == "Item" and s.get("selected") == 1)
            self.assertEqual(back["peek_top"], scrolled["peek_top"])
            self.assertEqual(back["preview"], scrolled["preview"])
            self.pty.send("N#")
            reverse = self.pty.wait(lambda s: "选中 34:1" in s.get("peek_title", "") and "/item" in s["peek_title"]
                                    and s.get("peek_top") == hit["peek_top"])
            self.assertEqual(reverse["marked"], "Item")
            self.pty.send("\x16")
            result = self.pty.wait(lambda s: s["windows"] == 2 and not s["popups"])
            self.assertEqual((result["name"], result["line"], result["col"]), ("new.txt", 34, 1))

    def test_narrow_titles_distinguish_same_address_and_show_missing_target(self):
        with self.pty.editor("forge", self.pty.file_setup):
            self.history(new="a\nb\nitem\nitem\n", old="a\nb\nitem\nitem\n")
            self.pty.send("/item\rn")
            self.pty.wait(lambda s: "选中 4:1" in s.get("peek_title", ""))
            self.pty.resize(48)
            self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == 40)
            self.pty.send("]")
            old = self.pty.wait(lambda s: "旧.txt" in s.get("peek_title", ""))
            self.assertIn("选中 3:1", old["peek_title"])
            self.pty.send("n[")
            back = self.pty.wait(lambda s: "new.txt" in s.get("peek_title", ""))
            self.assertIn("选中 4:1", back["peek_title"])
            self.pty.resize(20)
            self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == 12)
            (self.pty.state.parent / "旧.txt").write_text("no hits\n")
            self.pty.send("]")
            miss = self.pty.wait(lambda s: "无匹配" in s.get("peek_title", ""))
            self.assertEqual(miss["marked"], "")
            self.pty.send("\r[")
            hit = self.pty.wait(lambda s: s.get("selected") == 1 and "4:1" in s.get("peek_title", ""))
            self.assertIn("2/2", hit["peek_title"])

    def test_recall_relative_address_in_a_neighbor_then_restore_previous_selection(self):
        with self.pty.editor("anvil", self.pty.file_setup):
            self.history(new="one\ntwo\nabc\nlast\n", old="上\n  中文\n  邻居\n")
            self.pty.send(":+1:6\r]")
            self.peek(2)
            self.pty.send(":\x12")
            address = self.pty.wait(lambda s: ":+1:6▏" in s.get("peek_title", ""))
            self.assertEqual(address["marked"], "居")
            self.pty.send("\r[")
            restored = self.pty.wait(lambda s: "选中 4:4" in s.get("peek_title", ""))
            self.assertEqual(restored["marked"], "t")
            self.pty.send("]")
            self.pty.wait(lambda s: "选中 3:6" in s.get("peek_title", "") and s["marked"] == "居")
            self.pty.send("\x1b")
            self.pty.wait(lambda s: not s["preview"] and s.get("selected") == 2)
            self.pty.send("\x0c:\x12")
            fresh = self.pty.wait(lambda s: ":▏" in s.get("peek_title", ""))
            self.assertNotIn("历史", fresh["peek_title"])

    def test_changed_file_reindexes_instead_of_reusing_previous_position(self):
        with self.pty.editor("ember", self.pty.file_setup):
            self.history(new="a\nb\nitem\nitem\n")
            self.pty.send("/item\rn")
            self.pty.wait(lambda s: "选中 4:1" in s.get("peek_title", ""))
            self.pty.send("]")
            self.assertIn("无匹配", self.peek(2)["peek_title"])
            (self.pty.state.parent / "new.txt").write_text("a\nb\n--item\nitem\n")
            self.pty.send("[")
            changed = self.pty.wait(lambda s: "选中 3:3" in s.get("peek_title", ""))
            self.assertIn("1/2", changed["peek_title"])
            self.assertEqual(changed["marked"], "item")
            self.pty.send("\x0f\r")
            opened = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual((opened["name"], opened["line"], opened["col"]), ("new.txt", 3, 3))

    def test_each_file_has_its_own_jump_history_and_misses_stay_unopenable(self):
        with self.pty.editor("anvil", self.pty.file_setup):
            first = self.history()
            self.pty.send(":1\r/[context]\r]")
            second = self.peek(2)
            self.assertIn("无匹配", second["peek_title"])
            self.pty.send(".")
            self.pty.wait(lambda s: s.get("marked") == "文")
            self.pty.send("\x0f")
            self.pty.wait(lambda s: s.get("peek_title") == second["peek_title"])
            self.pty.send("\r\x16[")
            self.pty.wait(lambda s: s.get("selected") == 1 and s.get("marked") == "[context]")
            self.pty.send("\x0f")
            back = self.pty.wait(lambda s: "选中 1:1" in s.get("peek_title", ""))
            self.assertEqual((back["windows"], back["history"], back["marked"]), (1, 3, "r"))
            self.pty.send("\x0f")
            self.pty.wait(lambda s: s.get("peek_title") == first["peek_title"])
            self.pty.send("\x12\x12]\x12\r")
            opened = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual((opened["name"], opened["line"], opened["col"]), ("旧.txt", 2, 6))

    def test_wrap_to_hidden_row_and_compare_with_unsaved_source(self):
        with self.pty.editor("aether-kitty", self.pty.file_setup):
            for n in range(14):
                name = f"page-{n:02}.txt"
                (self.pty.state.parent / name).write_text(f"page {n}\n   内容\n")
                self.pty.send(f":edit {name}\r bd")
            self.pty.wait(lambda s: s["history"] == 14 and s["name"] == "text")
            self.pty.send("A draft\x1b")
            source = self.pty.wait(lambda s: s["mode"] == "n" and s["modified"])
            self.pty.send(" bhpage\x0c[")
            self.pty.wait(lambda s: "14/14 page-00.txt" in s.get("peek_title", ""))
            self.pty.send("\x1b")
            menu = self.pty.wait(lambda s: s["closed"] and not s["preview"])
            self.assertEqual(menu["selected"], 14)
            self.assertGreater(menu["panel"]["firstline"], 1)
            self.assertEqual(menu["panel"]["lastline"], 14)
            self.pty.send("\x0cJ\x18")
            opened = self.pty.wait(lambda s: s["windows"] == 2 and not s["popups"])
            self.assertEqual((opened["name"], opened["line"], opened["col"], opened["history"]),
                             ("page-00.txt", 2, 4, 13))
            self.pty.send("\x17w")
            draft = self.pty.wait(lambda s: s["origin"] == source["origin"])
            for key in ("name", "text", "line", "col", "modified"):
                self.assertEqual(draft[key], source[key], key)

    def test_click_next_once_and_clear_filter_without_losing_selection(self):
        with self.pty.editor("forge", self.pty.file_setup):
            first = self.history()
            self.title(first, "下个", preview=True, drag=True)
            self.pty.pump(.15)
            self.peek(1)
            self.title(first, "下个", preview=True, count=2)
            self.pty.pump(.15)
            self.peek(2)
            self.pty.send("\x0c")
            menu = self.pty.wait(lambda s: s["closed"] and not s["preview"])
            self.title(menu, "清空")
            cleared = self.pty.wait(lambda s: len(s["closed"]) == 3)
            self.assertEqual(cleared["selected"], 3)
            self.assertIn("旧.txt", cleared["closed"][2])
            self.pty.send("absent")
            empty = self.pty.wait(lambda s: "absent" in s.get("title", ""))
            self.assertNotIn("预览", empty["title"])
            self.assertNotIn("重开", empty["title"])
            self.title(empty, "清空")
            reset = self.pty.wait(lambda s: len(s["closed"]) == 3)
            self.assertEqual((reset["selected"], reset["history"]), (1, 3))

    def test_invalid_neighbor_preserves_preview_and_source(self):
        setup = self.pty.file_setup + """
function! DropOldRecord(timer) abort
  if filereadable('expire')
    call remove(g:vimrc_closed_buffers, str2nr(readfile('expire')[0]))
    call timer_stop(a:timer)
  endif
endfunction
autocmd VimEnter * call timer_start(25, function('g:DropOldRecord'), {'repeat': -1})
"""
        for case in ("deleted", "private", "expired", "replaced"):
            with self.subTest(case=case), self.pty.editor("ember", setup):
                first = self.history(".hidden.txt" if case == "private" else "旧.txt")
                if case == "deleted":
                    (self.pty.state.parent / "旧.txt").unlink()
                elif case in ("expired", "replaced"):
                    marker = self.pty.state.parent / "marker"
                    marker.write_text("-1" if case == "expired" else "0")
                    marker.rename(marker.with_name("expire"))
                    self.pty.wait(lambda s: s["history"] == 2)
                self.pty.send("]")
                self.pty.pump(.15)
                stayed = self.peek(1)
                for key in ("preview", "peek_title", "origin", "line", "col", "text", "name"):
                    self.assertEqual(stayed[key], first[key], key)
                self.assertEqual(stayed["history"], 2 if case in ("expired", "replaced") else 3)
                self.pty.send("\x1b")
                self.pty.wait(lambda s: not s["preview"] and s.get("selected") == 1)


if __name__ == "__main__":
    unittest.main()
