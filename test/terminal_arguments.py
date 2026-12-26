#!/usr/bin/env python3
"""Exercise the argument list and preview handoff in an interactive Vim."""

import os
import shutil
import subprocess
import unicodedata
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

    def test_bulk_export_keeps_unloaded_files_aliases_and_missing_buffers(self):
        names = [f"文件 {i:03d}/同名[1].txt" for i in range(300)]

        def launch(home):
            for name in names:
                path = home / name
                path.parent.mkdir()
                path.write_text("甲乙丙\n" * 3)
            (home / "alias").symlink_to(names[3])
            entries = [f"{name}:2:4" for name in names] + ["alias:3:7", f"{names[0]}:1:4"]
            (home / "list").write_text("\n".join(entries))
            return [terminal_drag.ROOT / "utils/jvide", "--files-from", "list"]

        with self.pty.editor("anvil", self.setup, launch=launch) as start:
            # Wipe one buffer while keeping the argument. It must still
            # export by filename alongside entries using existing buffers.
            self.pty.send(":bwipeout 3\r ba\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == len(names) + 2)
            expected = [[name, 2, 4] for name in names] + [[names[3], 3, 7], [names[0], 1, 4]]
            self.assertEqual(result["exported"], expected)
            self.assertEqual(result["pending"], start["pending"])

    def test_marks_survive_filter_changes_and_export_in_argument_order(self):
        with self.pty.editor("anvil", self.setup, launch=self.launch) as start:
            # Mark the two occurrences of the same file, drop one and add
            # a file under another filter, then export only marked entries.
            self.pty.send(" bafile\x02")
            both = self.pty.wait(lambda s: "已选 2" in s.get("title", ""))
            self.assertTrue(all(row.startswith("*") for row in both["args"]))
            self.pty.send("\x04\x15text\x04")
            self.pty.wait(lambda s: len(s["args"]) == 1 and "已选 2" in s["title"])
            self.pty.send("\x15file\t\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 2 and not s["popups"])
            self.assertEqual([item[1:] for item in result["local"]], [[17, 2], [22, 4]])
            self.assertEqual((result["localidx"], result["exported"]), (2, []))
            for key in ("pending", "origin", "line", "col", "index", "argc"):
                self.assertEqual(result[key], start[key], key)

    def click_title(self, menu, label):
        prefix = menu["title"].split(label)[0]
        x = menu["panel"]["col"] + 1 + sum(
            2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in prefix)
        for event in ("down", "up"):
            self.pty.mouse(event, menu["panel"]["line"], x)
        return x

    def test_marked_title_exports_to_source_window_by_click(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.pty.resize(112)
            self.pty.send(" ba\x04")
            menu = self.pty.wait(lambda s: "已选 1" in s.get("title", ""))
            self.assertIn("Ctrl-K 位置列表", menu["title"])
            self.click_title(menu, "位置列表")
            result = self.pty.wait(lambda s: s["local"] and not s["popups"])
            self.assertEqual([entry[1:] for entry in result["local"]], [[17, 2]])
            self.assertEqual((result["exported"], result["origin"]), ([], start["origin"]))

    def test_pick_positions_per_occurrence_then_export_or_discard(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.pty.send(" bafile\x0c:5:4\r\x0c")
            first = self.pty.wait(lambda s: "已选 1" in s.get("title", "") and not s["preview"])
            self.assertTrue(first["args"][0].endswith("5:4"))
            self.pty.send("\x0c]")
            self.pty.wait(lambda s: "预览 2/2" in s.get("peek_title", ""))
            self.pty.send(":18:4\r\x0c")
            second = self.pty.wait(lambda s: "已选 2" in s.get("title", "") and not s["preview"])
            self.assertEqual(second["selected"], 2)
            self.assertTrue(second["args"][1].endswith("18:4"))
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2 and not s["popups"])
            self.assertEqual([item[1:] for item in result["exported"]], [[5, 4], [18, 4]])
            self.assertEqual((result["qfidx"], result["pending"]), (2, start["pending"]))
            self.pty.send(":cclose\r bafile")
            fresh = self.pty.wait(lambda s: len(s["args"]) == 2)
            self.assertTrue(fresh["args"][0].endswith("2:4"))
            self.assertTrue(fresh["args"][1].endswith("22:4"))
            self.assertNotIn("已选", fresh["title"])

    def test_stale_pick_leaves_lists_intact_until_unmarked(self):
        with self.pty.editor("frost", self.setup, launch=self.launch):
            self.pty.send(" bafile\x0c:14:4\r\x0c")
            self.pty.wait(lambda s: "已选 1" in s.get("title", "") and not s["preview"])
            (self.pty.state.parent / "中文 file[3].txt").write_text("other\ncontent\n")
            self.pty.send("\x11\x0b\r\t")
            blocked = self.pty.wait(lambda s: s.get("selected") == 2)
            self.assertEqual((blocked["index"], blocked["exported"], blocked["local"]), (0, [], []))
            self.pty.send("\x10\x04")
            reset = self.pty.wait(lambda s: s["args"] and "已选" not in s["title"])
            self.assertTrue(reset["args"][0].endswith("2:4"))
            self.pty.send("\x0c:2:3\r\x0c\x16")
            split = self.pty.wait(lambda s: s["windows"] == 2 and not s["popups"])
            self.assertEqual((split["index"], split["line"], split["col"]), (1, 2, 3))

    excerpts = r"""
let g:watch_excerpts = 1
call setreg('"', 'original')
"""

    def test_line_ranges_round_trip_then_copy_marked_excerpts_in_argument_order(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.launch) as start:
            # Start with the last occurrence. Select towards the start of
            # the file, then reopen that selection to extend it by a row.
            self.pty.send(" bafile\t\x0cVkk\x0c")
            first = self.pty.wait(lambda s: s["args"] and s["args"][-1].endswith("20–22"))
            self.assertEqual((first["selected"], first["copied"]), (2, "original"))
            self.pty.send("\x0c")
            self.pty.wait(lambda s: "选行 20–22" in s.get("peek_title", ""))
            self.pty.send("k\x0c\x10\x0cVj\x0c")
            both = self.pty.wait(lambda s: len(s["args"]) == 2 and s["args"][0].endswith("2–3"))
            self.assertTrue(both["args"][1].endswith("19–22"))
            self.pty.send("\x15other\x04-none\x19")
            result = self.pty.wait(lambda s: "已复制 3 段" in s.get("title", ""))
            self.assertIn("无匹配", result["args"][0])
            name = "中文 file[3].txt"
            self.assertEqual(result["copied"], (
                f"`{name}:2-3`\n\n```\n中文 line 2\n中文 line 3\n```\n\n"
                "`other:1`\n\n```\npeer\n```\n\n"
                f"`{name}:19-22`\n\n```\n中文 line 19\n中文 line 20\n中文 line 21\n中文 line 22\n```\n"))
            self.assertEqual(result["regtype"], "V")
            for key in ("pending", "line", "col", "index", "exported", "local", "origin", "modified"):
                self.assertEqual(result[key], start[key], key)
            self.pty.send("\x15")
            self.pty.wait(lambda s: len(s["args"]) == 4 and s["selected"] == 3)
            self.pty.send("\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 3 and not s["popups"])
            self.assertEqual(exported["exported"], [[name, 2, 1], ["other", 1, 1], [name, 19, 1]])
            self.assertEqual(exported["ends"], [3, 0, 22])
            self.assertEqual((exported["qfidx"], exported["copied"]), (2, result["copied"]))

    def test_range_unmark_restores_position_and_location_export_includes_unsaved_lines(self):
        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.launch):
            self.pty.send("A draft\x1b")
            start = self.pty.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.pty.send(" ba\t\x0cVjj\x0c")
            self.pty.wait(lambda s: s["args"] and s["args"][1].endswith("2–4"))
            self.pty.send("\x04\x04\x10\x0cVk\x0c\x19")
            copied = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertTrue(copied["args"][1].endswith("2:4"))
            self.assertIn(f"{self.pty.source[15]}\n{start['text']}\n", copied["copied"])
            self.assertIn("`中文 file[3].txt:2`", copied["copied"])
            self.pty.send("\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 2)
            self.assertEqual([item[1:] for item in result["local"]], [[16, 1], [2, 4]])
            self.assertEqual((result["localends"], result["exported"]), ([17, 0], []))
            self.assertEqual((result["line"], result["modified"]), (17, 1))

    def test_changed_range_aborts_entire_copy_and_reopens_without_stale_anchor(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.launch):
            self.pty.send(" ba\x04\t\x0cVjj\x0c")
            self.pty.wait(lambda s: len(s["args"]) == 4 and s["args"][1].endswith("2–4"))
            (self.pty.state.parent / "中文 file[3].txt").write_text("changed\n" * 10)
            self.pty.send("\x19")
            failed = self.pty.wait(lambda s: "参数 2 已变化" in s.get("title", ""))
            self.assertEqual(failed["copied"], "original")
            self.pty.send("\x0c")
            fresh = self.pty.wait(lambda s: s["preview"])
            self.assertNotIn("选行 2–4", fresh["peek_title"])
            self.pty.send("Vj\x0c\x19")
            copied = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertIn("changed\nchanged\n", copied["copied"])

    def test_markdown_copy_requires_marks_and_rejects_protected_or_invalid_positions(self):
        def launch(home):
            (home / ".hidden").write_text("private\n")
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "text", ".hidden", "text:500:1"]

        with self.pty.editor("frost", self.setup + self.excerpts, launch=launch):
            self.pty.send(" ba\x19")
            unmarked = self.pty.wait(lambda s: "请先按 Ctrl-D" in s.get("title", ""))
            self.assertEqual(unmarked["copied"], "original")
            self.pty.send("\x04\t\x04text\x19")
            blocked = self.pty.wait(lambda s: "参数 2 不可复制" in s.get("title", ""))
            self.assertEqual(blocked["copied"], "original")
            self.pty.send("\x15\t\x04\t\x04\x19")
            invalid = self.pty.wait(lambda s: "参数 3 已变化" in s.get("title", ""))
            self.assertEqual(invalid["copied"], "original")

    def test_markdown_copy_is_bounded_and_local_only(self):
        def launch(home):
            return [terminal_drag.ROOT / "utils/jvide", "--tui", *(["text"] * 33)]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch):
            self.pty.send(" ba\x02\x19")
            blocked = self.pty.wait(lambda s: "最多复制 32 段" in s.get("title", ""))
            self.assertEqual(blocked["copied"], "original")
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.launch, SSH_TTY="/dev/pts/4"):
            self.pty.send(" ba\x04\x19\t")
            remote = self.pty.wait(lambda s: s.get("selected") == 2)
            self.assertEqual(remote["copied"], "original")

    def test_markdown_limit_counts_all_excerpts_of_the_same_file(self):
        def launch(home):
            (home / "sample").write_text(("文" * 3000 + "\n") * 65)
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "text", "sample", "sample"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch) as start:
            self.pty.send(" basample\x0cV:65\r\x0c\t\x0cV:65\r\x0c\x19")
            refused = self.pty.wait(lambda s: "超过 1 MiB" in s.get("title", ""))
            self.assertEqual([row.split()[-1] for row in refused["args"]], ["1–65", "1–65"])
            for key in ("copied", "regtype", "index", "line", "modified", "pending"):
                self.assertEqual(refused[key], start[key], key)

    def test_marked_copy_by_click_and_narrow_notice_keep_the_filter_editable(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.launch):
            self.pty.send(" ba\x04")
            menu = self.pty.wait(lambda s: "Ctrl-Y 复制" in s.get("title", ""))
            self.click_title(menu, "复制")
            one = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertIn(self.pty.source[16], one["copied"])
            self.pty.resize(24)
            self.pty.wait(lambda s: s["panel"]["width"] <= 24)
            self.pty.send("fle\x19")
            narrow = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertEqual(narrow["copied"], one["copied"])
            self.pty.send("\x01\x1b[Ci")
            edited = self.pty.wait(lambda s: len(s["args"]) == 2)
            self.assertTrue(edited["args"][0].endswith("2:4"))

    def test_pick_in_current_argument_uses_unsaved_buffer(self):
        with self.pty.editor("ember", self.setup, launch=self.launch):
            self.pty.send("A draft\x1b")
            self.pty.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.pty.send(" ba\x0c/draft\r\x0c")
            pick = self.pty.wait(lambda s: "已选 1" in s.get("title", "") and not s["preview"])
            self.pty.send("\r")
            result = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual((result["line"], result["col"]), (17, len(pick["text"].encode()) - 4))
            self.assertTrue(result["modified"])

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

    def test_hidden_marks_export_even_when_there_are_no_visible_rows(self):
        with self.pty.editor("anvil", self.setup, launch=self.launch):
            self.pty.send(" bafile\x02-none")
            self.pty.wait(lambda s: "已选 2" in s.get("title", "") and "无匹配" in s["args"][0])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2 and not s["popups"])
            self.assertEqual([item[1:] for item in result["exported"]], [[2, 4], [22, 4]])

    def test_focus_file_and_review_marks_keep_the_selected_occurrence(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.pty.send(" ba\x04\t\x06")
            focused = self.pty.wait(lambda s: len(s["args"]) == 2 and "本文件" in s["title"])
            self.assertEqual([r.split()[-1] for r in focused["args"]], ["2:4", "22:4"])
            self.pty.send("\t\x04\x12")
            marked = self.pty.wait(lambda s: len(s["args"]) == 1 and "仅标记" in s["title"])
            self.assertTrue(marked["args"][0].endswith("22:4"))
            self.pty.send("\x06")
            both = self.pty.wait(lambda s: len(s["args"]) == 2 and s["selected"] == 2)
            self.assertTrue(all(row.startswith("*") for row in both["args"]))
            self.pty.send("\x04")
            one = self.pty.wait(lambda s: len(s["args"]) == 1 and "仅标记 1" in s["title"])
            self.assertIn("text", one["args"][0])
            self.pty.send("\x04")
            reset = self.pty.wait(lambda s: len(s["args"]) == 4 and "参数列表" in s["title"])
            self.assertEqual((reset["selected"], reset["pending"]), (1, start["pending"]))
            self.assertFalse(any(row.startswith("*") for row in reset["args"]))

    def test_clear_combined_filters_and_restore_position_after_preview(self):
        with self.pty.editor("anvil", self.setup, launch=self.launch):
            self.pty.send(" ba\t\x06\x02\x12file\x0c]")
            self.pty.wait(lambda s: "预览 2/2" in s.get("peek_title", ""))
            self.pty.send(":13:4\r\x0c\x15")
            full = self.pty.wait(lambda s: len(s["args"]) == 4 and not s["preview"])
            self.assertEqual(full["selected"], 4)
            self.assertIn("已选 2", full["title"])
            self.pty.send("\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 2)
            self.assertEqual([item[1:] for item in result["local"]], [[2, 4], [13, 4]])
            self.assertEqual(result["localidx"], 2)

    def test_clear_scopes_with_empty_query_or_no_visible_marks(self):
        with self.pty.editor("frost", self.setup, launch=self.launch):
            self.pty.send(" ba\x04\t\x06\t\x12")
            empty = self.pty.wait(lambda s: s["args"] and "无匹配" in s["args"][0])
            self.assertIn("仅标记 1", empty["title"])
            self.pty.send("\x12")
            restored = self.pty.wait(lambda s: len(s["args"]) == 2 and s["selected"] == 2)
            self.assertTrue(restored["args"][1].endswith("22:4"))
            self.pty.send("\x12\x15")
            reset = self.pty.wait(lambda s: len(s["args"]) == 4)
            self.assertTrue(reset["args"][0].startswith("*"))
            self.assertEqual(reset["selected"], 4)
            self.assertIn("已选 1", reset["title"])

    def test_argument_shortcuts_respect_personal_mappings_and_local_lists(self):
        def launch(home):
            (home / ".vimrc.before").write_text("nnoremap ]a 23G\nnnoremap [AX 31G\n")
            return self.launch(home)

        with self.pty.editor("forge", self.setup, launch=launch):
            self.pty.send("]a")
            self.pty.wait(lambda s: s["line"] == 23 and s["index"] == 0)
            self.pty.send("[AX")
            self.pty.wait(lambda s: s["line"] == 31 and s["index"] == 0)
            self.pty.send(":arglocal text other text\r:JVideArgNext\r")
            other = self.pty.wait(lambda s: s["name"] == "other" and s["index"] == 1)
            self.pty.send("]A")
            last = self.pty.wait(lambda s: s["name"] == "text" and s["index"] == 2)
            self.assertGreater(last["listid"], 0)
            self.assertEqual((last["listid"], last["pending"]), (other["listid"], other["pending"]))

    @staticmethod
    def git(home, *args):
        # Keep the fixture independent of inherited worktree and index paths.
        env = {"HOME": str(home), "PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1"}
        subprocess.run(["git", *args], env=env, check=True, cwd=home, capture_output=True, timeout=10)

    @classmethod
    def changes(cls, home):
        cls.git(home, "init", "-q")
        for name in ("a.txt", "b file.txt", "c.txt"):
            (home / name).write_text("1\n2\n3\n4\n5\n")
        cls.git(home, "add", "--", "a.txt", "b file.txt", "c.txt")
        cls.git(home, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.org",
                "commit", "--no-gpg-sign", "-qm", "base")
        (home / "a.txt").write_text("1\n二\n3\n4\n五\n")
        (home / "b file.txt").write_text("one\n2\n3\nfour\n5\n")
        (home / "c.txt").write_text("1\n2\nthree\n4\n5\n")
        return [terminal_drag.ROOT / "utils/jvide", "--git-changes"]

    @classmethod
    def hunks(cls, home):
        command = cls.changes(home)
        (home / "a.txt").write_text("1\n  二字\n\n末行\n3\n4\n五\n")
        (home / "b file.txt").write_text("1\n3\n4\n5\n")
        return command + ["--path", "b file.txt", "--path", "a.txt"]

    def test_git_batch_selects_whole_hunks_skips_deletions_and_preserves_manual_ranges(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.hunks) as start:
            self.pty.send(" ba\x02")
            menu = self.pty.wait(lambda s: "已选 3" in s.get("title", ""))
            self.assertIn("Ctrl-S 选块", menu["title"])
            self.click_title(menu, "选块")
            selected = self.pty.wait(lambda s: "跳过 1" in s.get("title", ""))
            self.assertEqual([r.split()[-1] for r in selected["args"]], ["2–4", "7–7", "1:1"])
            self.assertFalse(selected["args"][2].startswith("*"))
            self.assertEqual(selected["copied"], "original")
            self.pty.send("\x0c")
            first = self.pty.wait(lambda s: "选行 2–4" in s.get("peek_title", ""))
            self.assertIn("2:3", first["peek_title"])
            self.pty.send("+\x0c\x13\x19")
            result = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertIn("1–5", result["args"][0])
            self.assertIn("1\n  二字\n\n末行\n3\n", result["copied"])
            self.assertNotIn("b file", result["copied"])
            self.pty.send("\t\x0b")
            exported = self.pty.wait(lambda s: len(s["local"]) == 2)
            self.assertEqual(exported["local"], [["a.txt", 1, 1], ["a.txt", 7, 1]])
            self.assertEqual((exported["localends"], exported["localidx"]), ([5, 7], 2))
            for key in ("exported", "pending", "origin", "line", "index"):
                self.assertEqual(exported[key], start[key])

    def test_git_batch_is_atomic_with_hidden_marks_and_changed_hunks(self):
        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.changes):
            self.pty.send(" ba\x06\x13")
            focused = self.pty.wait(lambda s: len(s["args"]) == 2 and s["args"][1].endswith("5–5"))
            self.assertEqual(focused["selected"], 1)
            self.pty.send("\x15")
            initial = self.pty.wait(lambda s: len(s["args"]) == 5)
            path = self.pty.state.parent / "c.txt"
            path.write_text("1\n2\nTHREE\n4\n5\n")
            self.pty.send("\x13\x19\x11\x0b")
            failed = self.pty.wait(lambda s: "参数 5 改动块已变化" in s.get("title", ""))
            for key in ("args", "pending", "copied", "local", "exported"):
                self.assertEqual(failed[key], initial[key])
            self.pty.send("\x1b")
            self.pty.wait(lambda s: "已选 2" in s.get("title", ""))
            self.pty.send("b file\x13\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 4)
            self.assertEqual(exported["ends"], [2, 5, 1, 4])
            self.assertEqual((exported["qfidx"], exported["copied"]), (3, "original"))

    def test_git_batch_rechecks_loaded_files_and_handles_only_deletions(self):
        with self.pty.editor("frost", self.setup + self.excerpts, launch=self.hunks):
            self.pty.send(" bab file\x13\x11\x19")
            failed = self.pty.wait(lambda s: "纯删除，无可选行" in s.get("title", ""))
            self.assertEqual((failed["copied"], failed["exported"]), ("original", []))
            self.pty.send("\x15\x13")
            self.pty.wait(lambda s: "已选 2" in s.get("title", ""))
            (self.pty.state.parent / "a.txt").write_text("changed on disk\n")
            self.pty.send("\x11\x19")
            stale = self.pty.wait(lambda s: "不可复制" in s.get("title", ""))
            self.assertEqual((stale["copied"], stale["exported"]), ("original", []))

    def test_git_batch_failure_survives_idle_clicks_and_redraw_until_dismissed(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.hunks):
            self.pty.send(":set updatetime=60\r bab file\x04\x13")
            blocked = self.pty.wait(lambda s: "纯删除，无可选行" in s.get("title", ""))
            self.pty.pump(.2)
            column = self.click_title(blocked, "纯删除")
            self.pty.wait(lambda s: s["held"] == column)
            self.pty.resize(29)
            frame = self.pty.wait(lambda s: s["panel"]["core_width"] == 24)
            self.pty.send("\x01")
            narrow = self.pty.wait(lambda s: s["seq"] >= frame["seq"] + 2)
            self.assertLessEqual(narrow["panel"]["width"], 29)
            self.assertIn("纯删除", narrow["title"])
            self.pty.resize(105)
            self.pty.wait(lambda s: s["panel"]["core_width"] == 76)
            self.pty.send("\x19\x0b\x11\x07")
            help_menu = self.pty.wait(lambda s: "按键" in s.get("title", ""))
            self.assertEqual((help_menu["copied"], help_menu["local"], help_menu["exported"]),
                             ("original", [], []))
            self.pty.send("\x1b")
            self.pty.wait(lambda s: "纯删除，无可选行" in s.get("title", ""))
            self.pty.send("\x1b")
            self.pty.wait(lambda s: "已选 1" in s.get("title", ""))
            self.pty.send("\x15\x13\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 2 and not s["popups"])
            self.assertEqual(exported["ends"], [4, 7])

    def test_git_batch_bounds_distinct_paths_and_uses_unstaged_filtered_hunks(self):
        def launch(home):
            files = [home / f"sample-{n:02d}" for n in range(34)]
            for path in files:
                path.write_text("staged\nold\n")
            self.git(home, "init", "-q")
            self.git(home, "add", "--", *files)
            for path in files:
                path.write_text("staged\nnew\nlast\n")
            return [terminal_drag.ROOT / "utils/jvide", "--git-changes", "--unstaged", "--exclude-path", files[-1]]

        with self.pty.editor("ember", self.setup + self.excerpts, launch=launch) as start:
            self.assertEqual(start["argc"], 33)
            self.pty.send(" ba\x13\x11")
            blocked = self.pty.wait(lambda s: "最多选 32 个文件" in s.get("title", ""))
            self.assertFalse(any(r.startswith("*") for r in blocked["args"]))
            self.pty.send("sample-3\x13\x19")
            copied = self.pty.wait(lambda s: "已复制 3 段" in s.get("title", ""))
            self.assertEqual(copied["copied"].count("new\nlast\n"), 3)
            self.assertNotIn("staged", copied["copied"])
            self.assertNotIn("sample-33", copied["copied"])

    def test_git_batch_at_the_location_limit_preserves_every_range(self):
        # Passing the whole menu through Vim9 type checks once per hunk
        # can make an otherwise linear selection stall on older Vim.
        def launch(home):
            path = home / "series.txt"
            self.git(home, "init", "-q")
            path.write_text("".join(f"{i}\nold\n" for i in range(5000)))
            self.git(home, "add", "--", path)
            path.write_text("".join(f"{i}\nnew\ncontinued\n" for i in range(5000)))
            return [terminal_drag.ROOT / "utils/jvide", "--git-changes", "--unstaged"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch) as start:
            self.assertEqual(start["argc"], 5000)
            self.pty.send(" ba\x13\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 5000 and not s["popups"])
            self.assertEqual(result["ends"], list(range(3, 15001, 3)))
            self.assertEqual(result["exported"], [["series.txt", i, 1] for i in range(2, 15000, 3)])
            self.assertEqual((result["line"], result["pending"]), (start["line"], start["pending"]))

    def test_git_hunks_select_original_ranges_and_round_trip_endpoints(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.hunks) as start:
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 3)
            self.assertEqual([row.split()[1] for row in menu["args"]], ["3行", "1行", "纯删"])
            self.pty.send("\x0c:6\rH")
            self.pty.wait(lambda s: "选行 2–4" in s.get("peek_title", ""))
            self.pty.send("o\t\x0c")
            self.pty.wait(lambda s: s["args"] and s["args"][0].endswith("2–4") and not s["preview"])
            self.pty.send("\x0co")
            self.pty.wait(lambda s: "4:1" in s.get("peek_title", ""))
            self.pty.send("o")
            restored = self.pty.wait(lambda s: "2:6" in s.get("peek_title", ""))
            self.assertEqual(restored["marked"], "字")
            self.pty.send("]H\x0c\x19")
            result = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertEqual(result["copied"], (
                "`a.txt:2-4`\n\n```\n  二字\n\n末行\n```\n\n"
                "`a.txt:7`\n\n```\n五\n```\n"))
            self.assertEqual(result["pending"], start["pending"])
            self.pty.send("\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual(exported["exported"], [["a.txt", 2, 1], ["a.txt", 7, 1]])
            self.assertEqual(exported["ends"], [4, 7])

    def test_git_pure_deletion_and_stale_hunk_cannot_copy_neighboring_lines(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.hunks):
            self.pty.send(" bab file\x0cHyM\x0c")
            rejected = self.pty.wait(lambda s: "纯删除" in s.get("peek_title", ""))
            self.assertEqual(rejected["copied"], "original")
            self.pty.send("Vj\x0c")
            manual = self.pty.wait(lambda s: len(s["args"]) == 1 and s["args"][0].endswith("1–2"))
            self.assertEqual(manual["copied"], "original")

        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.changes):
            # Same line number and file size, but different bytes since launch.
            (self.pty.state.parent / "c.txt").write_text("1\n2\nTHREE\n4\n5\n")
            self.pty.send(" bac.txt\x0cHM\x0c")
            rejected = self.pty.wait(lambda s: "改动块已变化" in s.get("peek_title", ""))
            self.assertEqual(rejected["copied"], "original")
            self.pty.send("\x1b")
            self.pty.wait(lambda s: s["preview"] and "改动块已变化" not in s["peek_title"])
            self.pty.send("\x1b")
            result = self.pty.wait(lambda s: not s["preview"])
            self.assertNotIn("已选", result["title"])
            self.assertEqual(result["copied"], "original")

    def test_git_hunk_normalizes_bom_crlf_and_unterminated_last_line(self):
        def launch(home):
            command = self.changes(home)
            (home / "a.txt").write_bytes("\ufeff甲\r\n乙\r\n丙".encode())
            return command + ["--path", "a.txt", "--path", "c.txt", "--tabs"]

        with self.pty.editor("frost", self.setup + self.excerpts, launch=launch):
            self.pty.send(":VimrcReload\r ba\x0cHy")
            copied = self.pty.wait(lambda s: s["copied"] != "original")
            self.assertEqual(copied["copied"], "甲\n乙\n丙\n")
            self.pty.send("q\x1b")
            self.pty.wait(lambda s: not s["popups"])
            self.pty.send(":arglocal\r ba\x0cH")
            local = self.pty.wait(lambda s: s["listid"] > 0 and s["preview"])
            self.assertNotIn("选行", local["peek_title"])
            self.assertNotIn("3行", local["args"][0])

    def test_git_change_navigation_restores_exact_hunks_and_honors_counts(self):
        with self.pty.editor("ember", self.setup, launch=self.changes) as start:
            self.assertEqual((start["argc"], start["line"]), (5, 2))
            self.pty.send("]a")
            second = self.pty.wait(lambda s: s["index"] == 1 and s["line"] == 5)
            self.assertEqual(second["mode"], "n")
            self.pty.send(" ba")
            current = self.pty.wait(lambda s: len(s["args"]) == 5)
            self.assertEqual(current["selected"], 2)
            self.pty.send("\x1b")
            self.pty.wait(lambda s: not s["popups"])
            self.pty.send("2]a")
            other = self.pty.wait(lambda s: s["index"] == 3 and s["line"] == 4)
            self.assertEqual(other["mode"], "n")
            self.pty.send("]A")
            self.pty.wait(lambda s: s["index"] == 4 and s["line"] == 3)
            self.pty.send("[A")
            back = self.pty.wait(lambda s: s["index"] == 2 and s["line"] == 1)
            self.assertEqual(back["name"], "b file.txt")
            self.pty.send("[a")
            self.pty.wait(lambda s: s["index"] == 1 and s["line"] == 5)
            self.pty.send("2]A")
            self.pty.wait(lambda s: s["index"] == 4 and s["line"] == 3)
            self.pty.send(":2JVideArgPrev!\r")
            first = self.pty.wait(lambda s: s["index"] == 0 and s["line"] == 2)
            self.assertEqual((first["origin"], first["exported"], first["local"]), (start["origin"], [], []))
            self.pty.send("7]a ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 5)
            self.assertEqual((menu["index"], menu["selected"]), (0, 1))
            self.assertEqual([row.split()[-1] for row in menu["args"]], ["2:1", "5:1", "1:1", "4:1", "3:1"])

    def test_missing_hunk_file_does_not_create_an_empty_buffer_or_consume_address(self):
        with self.pty.editor("anvil", self.setup, launch=self.changes) as start:
            (self.pty.state.parent / "b file.txt").unlink()
            self.pty.send("]A ba")
            unchanged = self.pty.wait(lambda s: len(s["args"]) == 5)
            self.assertEqual((unchanged["index"], unchanged["name"], unchanged["pending"]),
                             (0, "a.txt", start["pending"]))
            self.assertFalse((self.pty.state.parent / "b file.txt").exists())

    def test_new_preview_choice_supersedes_stale_carried_position(self):
        with self.pty.editor("forge", self.setup, launch=self.launch):
            self.pty.send(" bafile\x0c:5:4\r\x0c")
            self.pty.wait(lambda s: "已选 1" in s.get("title", "") and not s["preview"])
            (self.pty.state.parent / "中文 file[3].txt").write_text("changed\ncontent\n")
            self.pty.send("\x0c:2:2\r\r")
            result = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual((result["index"], result["line"], result["col"]), (1, 2, 2))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_rg_hits_survive_native_visits_and_do_not_leak_into_local_lists(self):
        def launch(home):
            (home / "hits.txt").write_text("head\nα user and user\nend\nuser\n")
            matches = subprocess.check_output(["rg", "--no-config", "--json", "user", "hits.txt"],
                                              cwd=home, timeout=10)
            (home / "hits.json").write_bytes(matches)
            return [terminal_drag.ROOT / "utils/jvide", "--rg-json", "hits.json"]

        with self.pty.editor("forge", self.setup, launch=launch):
            self.pty.send(":next\r:next\r ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 3)
            self.assertEqual(menu["pending"], {})
            self.assertEqual([row.split()[-1] for row in menu["args"]], ["2:4", "2:13", "4:1"])
            self.pty.send("\x10\r")
            hit = self.pty.wait(lambda s: not s["popups"] and s["index"] == 1)
            self.assertEqual((hit["line"], hit["col"]), (2, 13))
            self.pty.send(":arglocal\r ba")
            local = self.pty.wait(lambda s: len(s["args"]) == 3 and s["listid"] > 0)
            self.assertFalse(local["args"][0].endswith("2:4"))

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
