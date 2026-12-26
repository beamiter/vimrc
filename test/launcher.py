#!/usr/bin/env python3
"""Exercise the real launcher with isolated argv probes and Vim."""
import base64
import hashlib
import json
import os
import pty
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HOSTS = ("forge", "anvil", "ember", "frost", "aether")
PROFILE_INIT = "execute 'source ' . fnameescape($JTERM_VIM9_VIMRC)"


class Launcher(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="jvide-launch-")
        self.addCleanup(self.temp.cleanup)
        top = Path(self.temp.name)
        self.checkout = top / "JVide | # 空格"
        self.bin = top / "bin"
        self.home = top / "home"
        self.cwd = top / "my workspace"
        for directory in (self.bin, self.home, self.cwd, self.checkout / "utils"):
            directory.mkdir(parents=True)
        self.profile = self.checkout / ".vimrc"
        self.profile.touch()
        cli = self.checkout / "utils/jvide"
        shutil.copy2(ROOT / "utils/jvide", cli)
        self.link = self.bin / "jvide"
        self.link.symlink_to(cli)
        self.source = self.cwd / "测试 | $(touch BAD) #.py"
        self.source.write_text("one\n中文 x\n")
        self.env = {"HOME": str(self.home), "DISPLAY": ":fixture", "LANG": "C.UTF-8",
                    "PATH": f"{self.bin}:{Path(sys.executable).parent}:/usr/bin:/bin"}
        for name in (*HOSTS, "vim"):
            self.probe(self.bin / name)

    def probe(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("""#!/usr/bin/env python3
import os, sys, json
env = {k:os.getenv(k) for k in ('JTERM_VIM9_VIMRC','VIMINIT','JVIDE_OPEN_AT')}
env.update((k,v) for k,v in os.environ.items() if k.startswith(('JTERM_VIM9_', 'JTERM_JVIDE_', 'JVIDE_HUNK_DIGESTS')))
print(json.dumps([sys.argv, os.getcwd(), env]))
""")
        path.chmod(0o700)

    def invoke(self, *args, ok=True):
        proc = subprocess.run([self.link, *args], env=self.env, cwd=self.cwd,
                              text=True, capture_output=True, timeout=10, check=False)
        self.assertFalse((self.cwd / "BAD").exists())
        self.assertEqual(proc.returncode == 0, ok, proc.stderr)
        return json.loads(proc.stdout) if ok else proc.stderr

    def tty(self, *args, stdin=True, stdout=True, payload=None):
        # Exercise isatty() on both descriptors. Each probe writes a single
        # short line, small enough to fit in the PTY until the child exits.
        master, slave = pty.openpty()
        try:
            source = slave if stdin else subprocess.DEVNULL
            proc = subprocess.run([self.link, *args], env=self.env, cwd=self.cwd,
                                  stdin=source if payload is None else None, input=payload,
                                  stdout=slave if stdout else subprocess.PIPE,
                                  stderr=subprocess.PIPE, timeout=12, check=False)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertFalse((self.cwd / "BAD").exists())
            os.set_blocking(master, False)
            return os.read(master, 4096) if stdout else proc.stdout
        finally:
            os.close(slave)
            os.close(master)

    def test_plain_shell_keeps_vim_here_with_a_display_on_all_five_hosts(self):
        self.env.update(JTERM_VIM9_AUTO_GUI="0", WAYLAND_DISPLAY="wayland-fixture")
        for host in HOSTS:
            for suffix in ("", "-kitty"):
                with self.subTest(host=host, suffix=suffix):
                    self.env["TERM_PROGRAM"] = host.upper() + suffix
                    argv, cwd, env = json.loads(self.tty(self.source.name + ":2:4"))
                    self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile),
                                            "+call cursor(2, 4)", "+normal! zvzz", "--", str(self.source)])
                    self.assertEqual(cwd, str(self.cwd))
                    self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
                    self.assertIsNone(env["JVIDE_OPEN_AT"])
        for streams in ({"stdin": False}, {"stdout": False}):
            self.assertEqual(json.loads(self.tty(".", **streams))[0][1], "--ide")
        self.assertEqual(json.loads(self.tty("--host", "anvil"))[0][1], "--ide")
        self.assertEqual(json.loads(self.tty("--workspace"))[0], [str(self.bin / "aether"), str(self.cwd)])
        self.env["JVIDE_HOST"] = "frost"
        self.assertEqual(json.loads(self.tty("."))[0][:2], [str(self.bin / "frost"), "--ide"])

    def test_local_desktop_offer_preserves_user_routing_and_stays_child_local(self):
        self.env.update(JTERM_JVIDE_TUI="title-v1", JTERM_JVIDE_BACKGROUND="light")
        for host in HOSTS:
            self.env["TERM_PROGRAM"] = host + "-kitty"
            argv, _, env = json.loads(self.tty(self.source.name))
            self.assertEqual(argv[0], str(self.bin / "vim"))
            self.assertEqual(env["JTERM_JVIDE_TUI"], "title-v1")
            self.assertEqual(env["JTERM_JVIDE_BACKGROUND"], "light")
        self.assertIn(b"Current shell aether", self.tty("--doctor"))
        self.assertIn(b"Shell background light", self.tty("--doctor"))
        for mode in (["--terminal"], ["--workspace"], ["--host", "forge"]):
            env = json.loads(self.tty(*mode))[2]
            self.assertNotIn("JTERM_JVIDE_TUI", env)
            self.assertNotIn("JTERM_JVIDE_BACKGROUND", env)
        for key in ("TMUX", "STY", "ZELLIJ", "SSH_CLIENT", "VIM_TERMINAL", "JTERM_VIM9_AUTO_GUI"):
            self.env[key] = "1"
            self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
            del self.env[key]
        self.env["JTERM_JVIDE_TUI"] = "title-v2"
        self.assertNotIn(b"Shell background", self.tty("--doctor"))
        self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
        self.env.update(JTERM_JVIDE_TUI="title-v1", JTERM_VIM9_HOST_SOCKET="s",
                        JTERM_VIM9_HOST_TOKEN="test", JTERM_VIM9_FRONTEND="f", JTERM_VIM9_SHIM_DIR="dir")
        self.assertIn("JTERM_VIM9_HOST_SOCKET", json.loads(self.tty("."))[2])
        self.assertNotIn("JTERM_VIM9_HOST_SOCKET", json.loads(self.tty("--tui"))[2])

    def test_plain_shell_needs_an_explicit_terminal_signal_or_tui(self):
        self.env.update(TERM_PROGRAM="anvil", JTERM_VIM9_AUTO_GUI="1")
        self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
        self.env.pop("JTERM_VIM9_AUTO_GUI")
        self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
        for flag in ("false", "off"):
            self.env["JTERM_VIM9_AUTO_GUI"] = flag
            self.assertEqual(json.loads(self.tty("."))[0][0], str(self.bin / "vim"))
        self.env["TERM_PROGRAM"] = "other"
        self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
        self.env.update(JTERM_VIM9_HOST_SOCKET="fixture", JTERM_VIM9_HOST_TOKEN="private-test",
                        JTERM_VIM9_SHIM_DIR="shim", JTERM_VIM9_FRONTEND="host", JTERM_VIM9_AUTO_GUI="1")
        for args in ((), ("--here",)):
            argv, _, env = json.loads(self.tty(*args))
            self.assertEqual(argv[0], str(self.bin / "vim"))
            self.assertEqual(env["JTERM_VIM9_FRONTEND"], "host")
            self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "1")
        self.env["JVIDE_HOST"] = "frost"
        argv, _, env = json.loads(self.tty("--tui", "--literal", "--", "--terminal"))
        self.assertEqual(argv[-2:], ["--", str(self.cwd / "--terminal")])
        self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
        self.assertNotIn("JTERM_VIM9_HOST_TOKEN", env)

    def test_terminal_window_uses_a_literal_directory_and_drops_native_bootstrap(self):
        directory = self.cwd / "-项目 | # :2"
        directory.mkdir()
        self.env.update(JTERM_VIM9_VIMRC="old", VIMINIT=PROFILE_INIT, JVIDE_OPEN_AT="stale",
                        JTERM_VIM9_ROOT="old", JTERM_VIM9_ADDR="old", JTERM_VIM9_TOKEN="private-test",
                        JTERM_VIM9_HOST_SOCKET="old", JTERM_VIM9_HOST_TOKEN="private-test",
                        JTERM_VIM9_CONFIG="old", JTERM_VIM9_FRONTEND="old", JTERM_VIM9_SHIM_DIR="old")
        for host in HOSTS:
            argv, cwd, env = self.invoke("--host", host, "--terminal", "--", directory.name)
            self.assertEqual(argv, [str(self.bin / host), "--terminal", "--", str(directory)])
            self.assertEqual(cwd, str(self.cwd))
            self.assertEqual(env, {"JTERM_VIM9_VIMRC": None, "VIMINIT": None, "JVIDE_OPEN_AT": None,
                                   "JTERM_VIM9_AUTO_GUI": "0"})
        self.env["VIMINIT"] = "personal setting"
        self.env["JVIDE_HOST"] = "ember"
        local = self.checkout / "target/terminals/ember/current/ember"
        self.probe(local)
        argv, _, env = self.invoke("--terminal")
        self.assertEqual(argv, [str(local), "--terminal", "--", str(self.cwd)])
        self.assertEqual(env["VIMINIT"], "personal setting")
        self.assertIsNone(env["JTERM_VIM9_VIMRC"])
        for path in ("", self.source.name, self.source.name + ":2", "no-such-directory"):
            self.invoke("--terminal", path, ok=False)
        for modes in (("--terminal", "--workspace"), ("--terminal", "--here"), ("--terminal", "--tui"),
                      ("--tui", "--workspace"), ("--tui", "--here"), ("--tui", "--host", "forge"),
                      ("--here", "--host", "frost"), ("--tui", "--setup-debug"), ("--terminal", "--setup-debug")):
            self.invoke(*modes, ok=False)

    def test_tui_resolves_a_relative_vim_before_entering_the_project(self):
        self.env["PATH"] = os.path.relpath(self.bin, self.cwd) + ":" + self.env["PATH"]
        project = self.cwd / "项目:15"
        project.mkdir()
        argv, cwd, _ = self.invoke("--tui", project.name)
        self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile)])
        self.assertEqual(cwd, str(project))

    def test_layout_flags_force_tui_and_keep_each_path_literal(self):
        self.env.update(JVIDE_HOST="frost", JTERM_VIM9_HOST_TOKEN="private-test",
                        JTERM_VIM9_FRONTEND="host", JTERM_VIM9_AUTO_GUI="1", JVIDE_OPEN_AT="old")
        for flag, option in (("--vsplit", "-O"), ("--split", "-o"), ("--tabs", "-p")):
            argv, _, env = self.invoke(flag, "--", self.source.name + ":2:4", "-n", "+quit")
            self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile), option,
                                    "+call JVideOpenLayout([[2, 4], [0, 0], [0, 0]])", "--",
                                    str(self.source), str(self.cwd / "-n"), str(self.cwd / "+quit")])
            self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
            self.assertIsNone(env["JVIDE_OPEN_AT"])
            self.assertNotIn("JTERM_VIM9_HOST_TOKEN", env)
        literal = self.source.name + ":2:4"
        args = ("--tui", "--split", "--literal", "--", literal, "--host")
        expected = ["-o", "+call JVideOpenLayout([[0, 0], [0, 0]])", "--",
                    str(self.cwd / literal), str(self.cwd / "--host")]
        self.assertEqual(self.invoke(*args)[0][4:], expected)
        (self.cwd / literal).touch()
        self.assertEqual(self.invoke(*[a for a in args if a != "--literal"])[0][4:], expected)
        for bad in (("--split",), ("--tabs", "a"), ("a", "b"), ("--vsplit", "a", "."),
                    ("--split", "a", self.source.name + ":0"), ("--split", "--tabs", "a", "b"),
                    ("--host", "forge", "--vsplit", "a", "b")):
            self.invoke(*bad, ok=False)
        for flag in ("--terminal", "--here", "--workspace", "--setup-debug"):
            self.invoke(flag, "--split", "a", "b", ok=False)

    def test_tui_file_arguments_and_automatic_routing(self):
        self.env.update(JTERM_VIM9_AUTO_GUI="0", JTERM_VIM9_HOST_TOKEN="old", JVIDE_OPEN_AT="old")
        args = ("--", "-n", "+quit", self.source.name + ":2:4")
        expected = [str(self.bin / "vim"), "-N", "-u", str(self.profile),
                    '+call JVideOpenArguments({"2": [2, 4]})', "--",
                    str(self.cwd / "-n"), str(self.cwd / "+quit"), str(self.source)]
        self.assertEqual(self.invoke("--tui", *args)[0], expected)
        for host in HOSTS:
            with self.subTest(host=host):
                self.env["TERM_PROGRAM"] = host + "-kitty"
                argv, cwd, env = json.loads(self.tty(*args))
                self.assertEqual(argv, expected)
                self.assertEqual(cwd, str(self.cwd))
                self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
                self.assertNotIn("JTERM_VIM9_HOST_TOKEN", env)
                self.assertIsNone(env["JVIDE_OPEN_AT"])
        literal = self.source.name + ":2:4"
        self.assertEqual(self.invoke("--tui", "--literal", *args)[0][4:],
                         ["--", str(self.cwd / "-n"), str(self.cwd / "+quit"), str(self.cwd / literal)])
        for mode in (("--here",), ("--host", "frost"), ("--terminal",), ("--workspace",)):
            self.invoke(*mode, "a", "b", ok=False)
        for bad in (("a", "."), (".", "a"), ("a", self.source.name + ":0"), ("a", "b\n")):
            self.invoke("--tui", *bad, ok=False)

    def test_file_list_keeps_order_spaces_locations_and_literal_names(self):
        self.env.update(JVIDE_HOST="frost", JTERM_VIM9_HOST_TOKEN="old", JVIDE_OPEN_AT="old")
        paths = self.home / "file list.txt"
        point = self.source.name + ":2:4"
        paths.write_bytes(f"\r\n{point}\r\n space \n--host\n+quit\n\n{point}".encode())
        argv, cwd, env = self.invoke("--files-from", paths)
        self.assertEqual(cwd, str(self.cwd))
        self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile),
                                '+call JVideOpenArguments({"0": [2, 4], "4": [2, 4]})', "--",
                                str(self.source), str(self.cwd / " space "), str(self.cwd / "--host"),
                                str(self.cwd / "+quit"), str(self.source)])
        self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
        self.assertNotIn("JTERM_VIM9_HOST_TOKEN", env)
        self.assertIsNone(env["JVIDE_OPEN_AT"])
        paths.write_bytes(f"{point}\0\0{self.source}\0".encode())
        argv, _, _ = self.invoke("--tui", "--vsplit", "--null", "--files-from", paths, "--literal")
        self.assertEqual(argv[4:], ["-O", "+call JVideOpenLayout([[0, 0], [0, 0]])", "--",
                                    str(self.cwd / point), str(self.source)])

    def test_file_list_rejects_invalid_records_and_conflicting_options(self):
        paths = self.cwd / "files"
        self.invoke("--files-from", paths, ok=False)
        for data, reason in ((b"", "non-empty"), (b"\r\n\n", "non-empty"), (b".", "directories"),
                             (b"a\n.", "Path 2"), (b"a\0b", "--null for NUL"),
                             (f"a\n{self.source}:0".encode(), "Path 2")):
            with self.subTest(data=data):
                paths.write_bytes(data)
                self.assertIn(reason, self.invoke("--files-from", paths, ok=False))
        with paths.open("wb") as stream:
            stream.truncate(os.sysconf("SC_ARG_MAX") + 1)
        self.assertIn("too large", self.invoke("--files-from", paths, ok=False))
        paths.write_text(self.source.name)
        for flags in (("--host", "anvil"), ("--here",), ("--terminal",), ("--workspace",),
                      ("--doctor",), ("--setup-debug",), ("--at", "1:1"), ("--tabs",), (".",)):
            with self.subTest(flags=flags):
                self.invoke("--files-from", paths, *flags, ok=False)
        self.invoke("--null", self.source.name, ok=False)
        paths.write_text("a\nb\0")
        self.invoke("--files-from", paths, "-0", ok=False)

    def test_rg_json_preserves_order_literal_names_and_inverted_lines(self):
        self.env["JVIDE_HUNK_DIGESTS"] = "stale"
        paths = self.home / "matches.jsonl"
        literal = self.cwd / "+quit:2"
        literal.write_text("中文 x\n")
        (self.cwd / "+quit:2:1:8").touch()
        match = {"path": {"text": literal.name}, "line_number": 1, "lines": {"text": "中文 x\n"},
                 "submatches": [{"match": {"text": "x"}, "start": 7, "end": 8}]}
        inverted = {"path": {"bytes": base64.b64encode(os.fsencode(self.source.name)).decode()},
                    "lines": {"text": "one\n"}, "line_number": 1, "submatches": []}
        paths.write_text(json.dumps({"type": "match", "data": match}))
        self.assertEqual(self.invoke("--rg-json", paths)[0][4:],
                         ["+call JVideOpenMatches([[1,8]], 0)", "--", str(literal)])
        paths.write_text("\r\n".join(json.dumps({"type": "match", "data": row})
                                     for row in (match, inverted, match)))
        self.env.update(JVIDE_HOST="frost", JTERM_VIM9_ADDR="old")
        argv, _, env = self.invoke("--rg-json", paths, "--tabs")
        self.assertNotIn("JVIDE_HUNK_DIGESTS", env)
        self.assertEqual(argv[4:], ["-p", "+call JVideOpenMatches([[1,8],[1,1],[1,8]], 1)", "--",
                                    str(literal), str(self.source), str(literal)])
        self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
        self.assertNotIn("JTERM_VIM9_ADDR", env)
        for flags in (("--files-from", paths), ("--null",), ("--here",), ("--host", "ember"),
                      ("--doctor",), ("--at", "1:1"), ("more",)):
            with self.subTest(flags=flags):
                self.invoke("--rg-json", paths, *flags, ok=False)

    def test_rg_json_checks_every_event_before_launching(self):
        paths = self.cwd / "matches.jsonl"
        paths.write_text('{"type":"summary","data":{}}\n')
        self.assertIn("no matches", self.invoke("--rg-json", paths, ok=False))
        span = {"start": 0, "end": 3, "match": {"text": "one"}}
        data = {"path": {"text": self.source.name}, "line_number": 1, "lines": {"text": "one\n"},
                "submatches": [span]}
        good = json.dumps({"type": "match", "data": data}) + "\n"
        for invalid in ({"line_number": None}, {"line_number": True}, {"line_number": 2147483648},
                        {"path": {"text": "gone"}}, {"path": {"text": "."}}, {"path": {"text": "a\nb"}},
                        {"lines": {"bytes": "!!!!"}}, {"submatches": None}, {"submatches": [None]},
                        {"submatches": [dict(span, start=-1)]}, {"submatches": [dict(span, end=9)]},
                        {"submatches": [span, span]}, {"lines": {"bytes": "/w=="}},
                        {"lines": {"text": "中"}, "submatches": [{"start": 1, "end": 1, "match": {"text": ""}}]},
                        {"submatches": [dict(span, start=False)]}, {"submatches": [dict(span, end=1)]}):
            with self.subTest(invalid=invalid):
                paths.write_text(good + json.dumps({"type": "match", "data": {**data, **invalid}}))
                self.assertIn("line 2", self.invoke("--rg-json", paths, ok=False))
        paths.write_text(good + '{"type":"match"')
        self.assertIn("line 2", self.invoke("--rg-json", paths, ok=False))
        paths.write_text(good * 5001)
        self.assertIn("5000", self.invoke("--rg-json", paths, ok=False))
        paths.write_bytes(b" " * (1024 * 1024 + 1))
        self.assertIn("1 MiB", self.invoke("--rg-json", paths, ok=False))

    def git(self, *args):
        result = subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.com", *args],
                                cwd=self.cwd, env=self.env, check=True, capture_output=True, timeout=10)
        return result.stdout.strip()

    def test_git_changes_from_subdirectory_preserves_renames_and_ignores_fake_headers(self):
        root = self.cwd
        self.git("init", "-q")
        lines = [f"unchanged {i}\n" for i in range(30)]
        self.source.write_text("".join(lines))
        self.git("add", "--", self.source.name)
        self.git("commit", "-qm", "initial")
        renamed = root / "-改名 \\ \" ' | $(touch BAD) #.txt:21"
        self.git("mv", "--", self.source.name, renamed.name)
        lines[1:1] = ["++ another.txt\n", "@@ -1 +999 @@\n", "diff --git a/fake b/fake\n"]
        renamed.write_text("".join(lines))
        self.git("add", "--", renamed.name)
        lines[16] = "unstaged change\n"
        renamed.write_text("".join(lines))
        (root / "another.txt").touch()

        # Neither a configured diff program nor a text conversion may run.
        hook = self.bin / "external"
        hook.write_text("#!/bin/sh\ntouch BAD\nexit 1\n")
        hook.chmod(0o700)
        (root / ".gitattributes").write_text("* diff=fixture\n")
        for key, value in (("diff.fixture.textconv", "external"), ("diff.relative", "true"),
                           ("diff.srcPrefix", "source/"), ("diff.dstPrefix", "custom/"),
                           ("diff.interHunkContext", "99"), ("color.ui", "always")):
            self.git("config", key, value)
        self.env.update(JVIDE_HOST="frost", GIT_EXTERNAL_DIFF="external", GIT_DIFF_OPTS="--unified=8")
        self.cwd = root / "sub directory"
        self.cwd.mkdir()
        for quote in ("true", "false"):
            self.git("config", "core.quotePath", quote)
            argv, cwd, env = self.invoke("--git-changes", "--tabs")
            self.assertEqual(argv[4:], ["-p", "+call JVideOpenMatches([[2,1],[17,1]], 1, [3,1])",
                                         "--", str(renamed), str(renamed)])
            self.assertEqual(cwd, str(self.cwd))
            self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
            self.assertFalse((root / "BAD").exists())
        # Relative Git environment variables are interpreted from the caller,
        # even when the diff spans files outside the current directory.
        self.env.update(GIT_DIR="../.git", GIT_WORK_TREE="..")
        self.assertEqual(self.invoke("--git-changes", "--tabs")[0], argv)
        self.assertEqual(self.invoke("--git-changes", "--tabs", "--path", "../" + renamed.name)[0], argv)
        self.assertIn("no tracked text", self.invoke("--git-changes", "--path", self.source, ok=False))
        self.assertEqual(self.invoke("--git-changes", "--tabs", "--exclude-path", self.source)[0], argv)
        self.assertIn("no tracked text", self.invoke("--git-changes", "--exclude-path", renamed, ok=False))
        argv, _, _ = self.invoke("--git-changes", "--unstaged", "--exclude-path", self.source)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[17,1]], 0, [1])", "--", str(renamed)])
        self.assertFalse((root / "BAD").exists())

    def test_git_changes_deletion_anchors_and_non_text_changes(self):
        self.git("init", "-q")
        source = self.cwd / " a file "
        source.write_text("1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n")
        binary = self.cwd / "binary"
        binary.write_bytes(b"\x00old")
        link = self.cwd / "link"
        link.symlink_to(source.name)
        empty = self.cwd / "empty"
        empty.write_text("to remove\n")
        (self.cwd / "renamed").write_text("same\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        self.source.unlink()
        binary.write_bytes(b"\x00new")
        link.unlink()
        link.symlink_to(binary.name)
        self.git("mv", "renamed", "new name")
        (self.cwd / "untracked").write_text("ignore\n")
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        source.write_text("2\n3\n4\n6\n7\n8\n9\n")
        empty.write_text("")
        argv, _, env = self.invoke("--git-changes")
        self.assertEqual(argv[4:], [
            "+call JVideOpenMatches([[1,1],[3,1],[7,1],[1,1]], 0, [0,0,0,0])", "--",
            str(source), str(source), str(source), str(empty)])
        self.assertEqual(env["JVIDE_HUNK_DIGESTS"], hashlib.sha256(b"").hexdigest()[:16] * 4)

    def test_git_changes_requires_git_and_accepts_unborn_worktrees(self):
        self.env["GIT_CEILING_DIRECTORIES"] = str(self.cwd.parent)
        self.assertIn("Git working tree", self.invoke("--git-changes", ok=False))
        self.git("init", "-q")
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        self.git("add", "--", self.source.name)
        (self.cwd / "untracked").write_text("ignore me\n")
        self.assertIn("no tracked text", self.invoke("--git-changes", "--unstaged", ok=False))
        self.source.write_text("")
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        self.assertEqual(self.invoke("--git-changes", "--unstaged")[0][4:], [
            "+call JVideOpenMatches([[1,1]], 0, [0])", "--", str(self.source)])
        self.source.write_text("worktree\n")
        self.assertEqual(self.invoke("--git-changes", "--tui")[0][4:], [
            "+call JVideOpenMatches([[1,1]], 0, [1])", "--", str(self.source)])
        for flags in (("--files-from", self.source), ("--rg-json", "-"), ("--null",), ("--here",),
                      ("--host", "ember"), ("--doctor",), ("--setup-debug",), ("--workspace",),
                      ("--terminal",), ("--at", "1:1"), ("--split",), ("more",)):
            with self.subTest(flags=flags):
                self.invoke("--git-changes", *flags, ok=False)
        (self.bin / "python3").symlink_to(sys.executable)
        self.env["PATH"] = str(self.bin)
        self.assertIn("Git on PATH", self.invoke("--git-changes", ok=False))

    def test_git_unstaged_skips_unmerged_paths_even_with_a_stage_two_patch(self):
        root = self.cwd.rename(self.cwd.with_name("work tree [1]:*"))
        self.cwd = root
        self.source = root / self.source.name
        self.git("init", "-q")
        deleted = self.cwd / '冲突 "deleted"'
        deleted.write_text("base\n")
        both = self.cwd / "both"
        both.write_text("first\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "base")
        self.git("checkout", "-qb", "theirs")
        deleted.unlink()
        both.write_text("theirs\n")
        self.git("commit", "-qam", "theirs")
        self.git("checkout", "-qb", "ours", "HEAD~1")
        deleted.write_text("ours\n")
        both.write_text("ours\n")
        self.git("commit", "-qam", "ours")
        with self.assertRaises(subprocess.CalledProcessError) as conflict:
            self.git("merge", "--no-edit", "theirs")
        self.assertEqual(conflict.exception.returncode, 1)
        self.assertEqual(len(self.git("ls-files", "-u").splitlines()), 5)
        # Git emits both a combined diff with a fake +++ path and a
        # regular stage-2 diff for the manually edited modify/delete case.
        both.write_text("+ ../fake\n")
        deleted.write_text("manual resolution\n")
        self.cwd /= "subdirectory"
        self.cwd.mkdir()
        self.assertIn("no tracked text", self.invoke("--git-changes", "--unstaged", ok=False))
        self.source.write_text("one\nnormal edit\n")
        argv, _, _ = self.invoke("--git-changes", "--unstaged")
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[2,1]], 0, [1])", "--", str(self.source)])
        # From outside the worktree Git interprets pathspecs at its root.
        # The unresolved files must still be skipped alongside a normal edit.
        self.cwd = root.parent
        self.env.update(GIT_DIR=f"{root.name}/.git", GIT_WORK_TREE=root.name)
        self.assertEqual(self.invoke("--git-changes", "--unstaged")[0], argv)
        self.env["GIT_LITERAL_PATHSPECS"] = "1"
        self.assertIn("no tracked text", self.invoke("--git-changes", "--unstaged",
                                                   "--path", deleted, ok=False))

    def test_git_changes_refuses_partial_lists(self):
        self.git("init", "-q")
        many = self.cwd / "a"
        many.write_text("".join(f"{i}\n" for i in range(10002)))
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        many.write_text("".join(f"{i}{' changed' if i % 2 else ''}\n" for i in range(10002)))
        self.assertIn("5000", self.invoke("--git-changes", ok=False))
        self.source.write_text("one\nonly this\n")
        self.assertEqual(self.invoke("--git-changes", "--path", self.source)[0][5:], ["--", str(self.source)])
        self.assertEqual(self.invoke("--git-changes", "--exclude-path", many)[0][5:], ["--", str(self.source)])
        many.write_text("a valid hunk\n")
        (self.cwd / "z\ninvalid").write_text("also changed\n")
        self.git("add", "--all")
        self.assertIn("one line", self.invoke("--git-changes", ok=False))
        self.assertEqual(self.invoke("--git-changes", "--path", many)[0][5:], ["--", str(many)])

    def test_git_paths_are_literal_relative_to_the_caller_and_keep_git_order(self):
        root = self.cwd
        self.git("init", "-q")
        names = ["keeper", "x[1]", "x1", "*", ":(glob)*", "--staged", ":!keeper", "子目录/文 件:2"]
        files = [root / "src" / name for name in names]
        sibling = root / "src2/other"
        for file in [*files, sibling]:
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("old\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        for file in [*files, sibling]:
            file.write_text("changed\n")
        self.git("config", "diff.relative", "true")
        self.cwd = root / "src"
        self.env.update(GIT_DIR="../.git", GIT_WORK_TREE="..")
        for name in names:
            with self.subTest(name=name):
                argv, cwd, _ = self.invoke("--git-changes", "--path=" + name)
                self.assertEqual(argv[5:], ["--", str(self.cwd / name)])
                self.assertEqual(cwd, str(self.cwd))
        # Duplicates, nested scopes and argument order must not multiply hunks.
        argv, _, _ = self.invoke("--git-changes", "--path", "../src2", "--path", files[-1],
                                 "--path", "子目录", "--path", "keeper", "--path", sibling)
        self.assertEqual(argv[5:], ["--", str(files[0]), str(files[-1]), str(sibling)])
        self.assertEqual(self.invoke("--git-changes", "--path", ".")[0][6:], sorted(map(str, files)))
        self.assertEqual(self.invoke("--git-changes", "--path", root)[0], self.invoke("--git-changes")[0])
        self.assertIn("no tracked text", self.invoke("--git-changes", "--path", "*.txt", ok=False))
        argv, _, _ = self.invoke("--git-changes", "--exclude-path", ".")
        self.assertEqual(argv[5:], ["--", str(sibling)])
        argv, _, _ = self.invoke("--git-changes", "--unstaged", "--exclude-path", "*", "--path", ".",
                                 "--exclude-path", ":(glob)*", "--exclude-path", "x[1]", "--path", "x[1]",
                                 "--exclude-path=--staged", "--exclude-path", "子目录", "--exclude-path", files[-1])
        self.assertEqual(argv[6:], sorted(str(self.cwd / name) for name in ("keeper", "x1", ":!keeper")))
        self.assertIn("no tracked text", self.invoke("--git-changes", "--exclude-path", root, ok=False))

    def test_git_paths_reject_escapes_and_other_launch_modes(self):
        self.git("init", "-q")
        self.git("add", "--all")
        (self.cwd / "outside").symlink_to(self.home)
        for option in ("--path", "--exclude-path"):
            for value in ("", "../sibling", self.home, "outside", "outside/file", "line\nbreak"):
                with self.subTest(option=option, value=value):
                    self.invoke("--git-changes", "--path", ".", option, value, ok=False)
        self.env["JVIDE_HUNK_DIGESTS"] = "stale"
        for flags in (("--tui",), ("--here",), ("--host", "forge"), ("--files-from", self.source)):
            with self.subTest(flags=flags):
                for extra in (("--path", "."), ("--exclude-path", "."), ("--unstaged",)):
                    self.assertIn("require --git-changes", self.invoke(*flags, *extra, ok=False))
                self.assertNotIn("JVIDE_HUNK_DIGESTS", self.invoke(*flags)[2])
        for flags in (("--base", "HEAD"), ("--merge-base",), ("--merge-base", "--base", "HEAD")):
            self.assertIn("error: --unstaged", self.invoke("--git-changes", "--unstaged", *flags, ok=False))

    def test_git_hunk_digests_use_vim_lines_and_preserve_interior_bom(self):
        self.git("init", "-q")
        self.source.write_bytes(b"old one\r\nold two\r\nsame\r\nold end")
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        self.source.write_bytes("\ufeff中文\r\n\r\n  新\t \r\nsame\r\n\ufeff终".encode())
        self.env["JVIDE_HUNK_DIGESTS"] = "stale"
        argv, _, env = self.invoke("--git-changes", "--path", self.source)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,1],[5,1]], 0, [3,1])",
                                    "--", str(self.source), str(self.source)])
        expected = "".join(hashlib.sha256(text.encode()).hexdigest()[:16]
                           for text in ("中文\n\n  新\t \n", "\ufeff终\n"))
        self.assertEqual(env["JVIDE_HUNK_DIGESTS"], expected)

    def test_git_changes_resolves_a_commit_or_branch_fork_in_real_vim(self):
        result, source = self.real_vim()
        self.git("init", "-q")
        self.git("add", "--", source.name)
        self.git("commit", "-qm", "fork")
        self.git("checkout", "-qb", "target")
        lines = source.read_text().splitlines(keepends=True)
        lines[149] = "target branch only\n"
        source.write_text("".join(lines))
        self.git("commit", "-qam", "upstream")
        self.git("tag", "-am", "annotated tag", "release")

        self.git("checkout", "-qb", "topic", "HEAD~1")
        lines = source.read_text().splitlines(keepends=True)
        lines[9] = "topic commit\n"
        source.write_text("".join(lines))
        self.git("commit", "-qam", "topic")
        lines[37] = "staged\n"
        source.write_text("".join(lines))
        self.git("add", "--", source.name)
        lines.insert(4, "unstaged insertion\n")
        source.write_text("".join(lines))
        self.cwd /= "subdirectory"
        self.cwd.mkdir()
        self.env.update(GIT_DIR="../.git", GIT_WORK_TREE="..")
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let views = map(getwininfo(), {_, w -> [fnamemodify(bufname(w.bufnr), ':p'), getcurpos(w.winid)[1:2]]})
  call writefile([json_encode([views, g:jvide_search_hits])], $RESULT)
  qall!
endfunction
autocmd VimEnter * call Record()
""")
        for flags, rows in (([], [5, 39]), (["--base", "HEAD~1"], [5, 11, 39]),
                            (["--base", "target"], [5, 11, 39, 151]),
                            (["--base=release"], [5, 11, 39, 151]),
                            (["--base", "target", "--merge-base"], [5, 11, 39]),
                            (["--base", "target", "--merge-base", "--path", "../" + source.name,
                              "--exclude-path", "."], [5, 11, 39])):
            with self.subTest(flags=flags):
                self.tty("--git-changes", "--tabs", *flags)
                points = [[row, 1] for row in rows]
                self.assertEqual(json.loads(result.read_text()), [
                    [[str(source), point] for point in points], points])
                result.unlink()

    def test_git_base_requires_one_commit_and_a_shared_history_for_merge_base(self):
        for flags in (("--base", "HEAD"), ("--merge-base",), ("--git-changes", "--merge-base"),
                      ("--tui", "--base", "HEAD"), ("--rg-json", "-", "--base", "tag")):
            with self.subTest(flags=flags):
                self.assertIn("require", self.invoke(*flags, ok=False))
        self.git("init", "-q")
        self.git("add", "--", self.source.name)
        self.assertIn("error: --base", self.invoke("--git-changes", "--base", "HEAD", ok=False))
        self.git("commit", "-qm", "root")
        self.git("tag", "blob", "HEAD:" + self.source.name)
        self.git("tag", "original")
        self.source.write_text("this hunk would be visible against HEAD\n")
        for rev in ("", "--help", "-p", "missing", "blob", "HEAD^{tree}", "^HEAD",
                    "HEAD^!", "HEAD..HEAD", "HEAD...HEAD", "HEAD\nHEAD", "HEAD:foo"):
            with self.subTest(rev=rev):
                self.assertIn("error: --base", self.invoke("--git-changes", "--base=" + rev, ok=False))
        self.invoke("--git-changes", "--base", "HEAD", "--base", "original", ok=False)
        self.git("checkout", "-q", "--orphan", "unrelated")
        self.git("commit", "-qam", "independent history")
        self.assertEqual(self.invoke("--git-changes", "--base", "original")[0][-1], str(self.source))
        self.assertIn("common ancestor", self.invoke("--git-changes", "--base", "original",
                                                     "--merge-base", ok=False))

    def test_review_does_not_interrupt_navigation_with_a_server_install_dialog(self):
        result, source = self.real_vim()
        self.git("init", "-q")
        self.git("add", "--", source.name)
        # Simulate an asynchronous missing-server event with no daemon,
        # no installation and no dependence on locally available servers.
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
let g:simplecc_auto_start = 0
execute 'set runtimepath^=' .. fnameescape(g:jvide_root .. '/runtime')
runtime plugin/simplecc.vim
runtime autoload/simplecc.vim
function! Record() abort
  let prompt = get(g:, 'simplecc_prompt_install', 1)
  if !prompt
    let sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid
    call call(function(printf('<SNR>%d_OnServerStatus', sid)),
          \ [{'server': 'fixture', 'status': 'notFound', 'installable': v:true}])
  endif
  call writefile([json_encode([prompt, g:simplecc_auto_install, exists(':SimpleCCInstall')])], $RESULT)
  qall!
endfunction
autocmd VimEnter * call Record()
""")

        def check(prompt, *flags):
            self.tty(*flags)
            self.assertEqual(json.loads(result.read_text()), [prompt, 0, 2])
            result.unlink()

        check(1, "--tui", source.name)
        check(0, "--git-changes")
        (self.home / ".vimrc.before").write_text("let g:simplecc_prompt_install = 1\n")
        check(1, "--git-changes")

    def test_git_changes_does_not_choose_between_multiple_merge_bases(self):
        self.git("init", "-q")
        self.git("add", "--", self.source.name)
        self.git("commit", "-qm", "root")
        # Two independent merges of the same parents have two best bases.
        a = self.git("commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "a")
        b = self.git("commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "b")
        left = self.git("commit-tree", "HEAD^{tree}", "-p", a, "-p", b, "-m", "left")
        right = self.git("commit-tree", "HEAD^{tree}", "-p", b, "-p", a, "-m", "right")
        self.git("update-ref", "HEAD", left)
        self.assertIn("Multiple merge bases", self.invoke("--git-changes", "--base", right,
                                                         "--merge-base", ok=False))

    def test_git_changes_worktree_views_and_repeated_arguments_in_real_vim(self):
        result, source = self.real_vim()
        self.git("init", "-q")
        self.git("add", "--", source.name, self.source.name)
        self.git("commit", "-qm", "initial")
        lines = source.read_text().splitlines(keepends=True)
        lines[37] = "staged\n"
        source.write_text("".join(lines))
        self.git("add", "--", source.name)
        lines[4:4] = ["added\n", "before staged\n"]
        del lines[149]
        source.write_text("".join(lines))
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let views = []
  if tabpagenr('$') > 1 || winnr('$') > 1
    let views = map(getwininfo(), {_, w -> [fnamemodify(bufname(w.bufnr), ':p'), getcurpos(w.winid)[1:2]]})
  else
    for cmd in [''] + repeat(['next'], argc() - 1)
      execute cmd
      call add(views, [expand('%:p'), [line('.'), col('.')]])
    endfor
  endif
  let meta = [get(g:, 'jvide_git_hunks', {}), exists('$JVIDE_HUNK_DIGESTS')]
  call writefile([json_encode([views, g:jvide_search_hits, argc(), tabpagenr('$')]), json_encode(meta)], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        points = [[5, 1], [40, 1], [149, 1]]
        digests = "".join(hashlib.sha256(text).hexdigest()[:16]
                          for text in (b"added\nbefore staged\n", b"staged\n", b""))
        for flags, tabs in (([], 1), (["--tabs"], 3)):
            with self.subTest(flags=flags):
                self.tty("--git-changes", *flags)
                state, meta = map(json.loads, result.read_text().splitlines())
                self.assertEqual(state, [[[str(source), point] for point in points], points, 3, tabs])
                self.assertEqual(meta, [{"counts": [2, 1, 0], "digests": digests}, 0])
                result.unlink()
        self.source.write_text("exclude this change\n")
        points = [[5, 1], [149, 1]]
        for layout in ([], ["--tabs"], ["--split"], ["--vsplit"]):
            with self.subTest(unstaged=True, layout=layout):
                self.tty("--git-changes", "--unstaged", "--path", ".", "--exclude-path", self.source, *layout)
                state, meta = map(json.loads, result.read_text().splitlines())
                self.assertEqual(state, [[[str(source), point] for point in points], points, 2,
                                         2 if layout == ["--tabs"] else 1])
                self.assertEqual(meta, [{"counts": [2, 0], "digests": digests[:16] + digests[-16:]}, 0])
                result.unlink()

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for the end-to-end JSON test")
    def test_rg_json_pipe_restores_keyboard_and_opens_each_multiline_hit_in_real_vim(self):
        result, other = self.real_vim()
        other.write_text("context\n编 A汉\n文 x汉 x汉\nlast\n")
        payload = subprocess.check_output(["rg", "--no-config", "--json", "-U", "-C1",
                                           r"A汉\n文|x汉", other.name], cwd=self.cwd, timeout=10)
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let states = []
  for cmd in ['', 'next', 'next']
    execute cmd
    call add(states, [expand('%:p'), line('.'), col('.')])
  endfor
  call writefile([json_encode([has('ttyin'), argc(), states])], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        self.tty("--rg-json", "-", payload=payload)
        self.assertEqual(json.loads(result.read_text()), [1, 3, [
            [str(other), 2, 5], [str(other), 3, 5], [str(other), 3, 10]]])

    def real_vim(self):
        target = shutil.which(os.getenv("VIM9_TEST_VIM") or "vim")
        (self.bin / "vim").unlink()
        (self.bin / "vim").symlink_to(target)
        self.profile.unlink()
        self.profile.symlink_to(ROOT / ".vimrc")
        result = self.cwd / "startup.json"
        self.env.update(TERM="xterm-256color", TERM_PROGRAM="forge-kitty", RESULT=str(result),
                        VIMRC_SKIP_PLUGINS="1", VIMRC_SKIP_UPDATE_CHECK="1")
        other = self.cwd / "第二个 file:10"
        other.write_text("".join(f"中文 {i}\n" for i in range(1, 200)))
        return result, other

    def test_piped_file_list_restores_keyboard_and_opens_real_vim_tabs(self):
        result, other = self.real_vim()
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let views = map(getwininfo(), {_, w -> [fnamemodify(bufname(w.bufnr), ':p'), getcurpos(w.winid)[1:2]]})
  call writefile([json_encode([has('ttyin'), tabpagenr('$'), views])], $RESULT)
  qall!
endfunction
autocmd VimEnter * call Record()
""")
        self.tty("--tabs", "-0", "--files-from", "-",
                 payload=f"{other.name}:20:4\0{self.source.name}:2:4\0{other.name}:90\0".encode())
        self.assertEqual(json.loads(result.read_text()), [1, 3, [
            [str(other), [20, 4]], [str(self.source), [2, 4]], [str(other), [90, 1]]]])

    def test_argument_positions_follow_indices_only_once_in_real_vim(self):
        result, other = self.real_vim()
        self.env["JTERM_VIM9_AUTO_GUI"] = "0"
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo= shortmess+=F
function! Record() abort
  let states = []
  for cmd in ['', '3argument', 'previous', 'next', 'next', 'next', 'call cursor(66, 4)', 'first', 'last']
    execute cmd
    silent doautocmd SafeState
    call add(states, [argidx(), expand('%:p'), line('.'), col('.')])
  endfor
  call writefile([json_encode([winnr('$'), tabpagenr('$'), states, exists('#jvide_argument_points#BufWinEnter')])], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        self.tty(other.name + ":20:4", self.source.name + ":2:5", other.name + ":100",
                 other.name + ":1", other.name + ":150:4")
        self.assertEqual(json.loads(result.read_text()), [1, 1, [
            [0, str(other), 20, 4], [2, str(other), 100, 1], [1, str(self.source), 2, 4],
            [2, str(other), 100, 1], [3, str(other), 1, 1], [4, str(other), 150, 4],
            [4, str(other), 66, 4], [0, str(other), 66, 1], [4, str(other), 66, 1]], 0])

    def test_replaced_argument_list_cannot_reuse_positions(self):
        result, other = self.real_vim()
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo= shortmess+=F
function! Record() abort
  arglocal
  next
  let local_position = line('.')
  argglobal
  first
  2argdelete
  argadd replacement
  next
  call writefile([json_encode([local_position, expand('%:t'), line('.'), exists('#jvide_argument_points#BufWinEnter')])], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        (self.cwd / "replacement").write_text("x\n" * 50)
        self.tty("--tui", self.source.name, other.name + ":20:4")
        self.assertEqual(json.loads(result.read_text()), [1, "replacement", 1, 0])

    def test_layout_positions_real_vim_views_including_the_same_buffer(self):
        result, other = self.real_vim()
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let views = map(getwininfo(), {_, w -> [fnamemodify(bufname(w.bufnr), ':p'), getcurpos(w.winid)[1:2]]})
  let hits = get(g:, 'jvide_search_hits', [])
  call writefile([json_encode([winlayout()[0], tabpagenr('$'), argidx(), views, argc(), hits, execute('messages')])], $RESULT)
  qall!
endfunction
autocmd VimEnter * call Record()
""")
        # Use the same three locations for positional paths and structured
        # search hits. Two independent views of "other" share one buffer.
        views = [[str(other), [20, 4]], [str(self.source), [2, 4]], [str(other), [150, 1]]]
        points = [point for _, point in views]
        hits = []
        for path, line, term in ((other, 20, "文"), (self.source, 2, "文"), (other, 150, "中")):
            text = path.read_text().splitlines(keepends=True)[line - 1]
            start = text.encode().index(term.encode())
            span = {"start": start, "end": start + len(term.encode()), "match": {"text": term}}
            hits.append(json.dumps({"type": "match", "data": {
                "path": {"text": path.name}, "line_number": line,
                "lines": {"text": text}, "submatches": [span]}}))
        payload = "\n".join(hits).encode()
        for flag, layout, tabs in (("--vsplit", "row", 1), ("--split", "col", 1), ("--tabs", "leaf", 3)):
            with self.subTest(layout=flag, source="paths"):
                self.tty(flag, other.name + ":20:4", self.source.name + ":2:4", other.name + ":150")
                state = json.loads(result.read_text())
                self.assertEqual(state[:-1], [layout, tabs, 0, views, 3, []])
                self.assertNotIn("已显示", state[-1])
                result.unlink()
            with self.subTest(layout=flag, source="rg-json"):
                self.tty(flag, "--rg-json", "-", payload=payload)
                state = json.loads(result.read_text())
                self.assertEqual(state[:-1], [layout, tabs, 0, views, 3, points])
                self.assertNotIn("已显示", state[-1])
                result.unlink()
        with (self.home / ".vimrc.local").open("a") as profile:
            profile.write("set tabpagemax=2\n")
        self.tty("--tabs", other.name + ":20", self.source.name, other.name + ":150")
        state = json.loads(result.read_text())
        self.assertEqual((state[1], state[4]), (2, 3))
        self.assertIn("已显示 2/3", state[-1])
        result.unlink()
        self.tty("--tabs", "--rg-json", "-", payload=payload)
        state = json.loads(result.read_text())
        self.assertEqual(state[:-1], ["leaf", 2, 0, views[:2], 3, points])
        self.assertIn("已显示 2/3", state[-1])

    def test_doctor_reports_the_selected_route_without_starting_it(self):
        self.env.update(TERM_PROGRAM="ember-kitty", JTERM_VIM9_AUTO_GUI="0", JTERM_VIM9_TOKEN="private-test")
        self.assertIn(b"Launch --tui", self.tty("--doctor"))
        report = self.tty("--doctor", "--host", "frost", "--terminal")
        self.assertIn("Launch --terminal · frost", report.decode())
        self.assertNotIn(b"private-test", report)

    def test_tui_opens_a_real_vim_on_the_requested_cjk_byte(self):
        target = shutil.which(os.getenv("VIM9_TEST_VIM") or "vim")
        self.assertIsNotNone(target)
        (self.bin / "vim").unlink()
        (self.bin / "vim").symlink_to(target)
        result = self.cwd / "startup.json"
        self.env.update(TERM="xterm-256color", TERM_PROGRAM="anvil-kitty", JVIDE_HOST="frost",
                        JTERM_VIM9_ADDR="old", JTERM_VIM9_TOKEN="private-test", RESULT=str(result))
        self.profile.write_text(r"""
set noloadplugins noswapfile viminfo=
autocmd VimEnter * call writefile([json_encode([expand('%:p'), line('.'), col('.'),
      \ $JTERM_VIM9_AUTO_GUI, exists('$JTERM_VIM9_ADDR'), exists('$JTERM_VIM9_TOKEN')])], $RESULT) | qall!
""")
        self.tty("--tui", self.source.name + ":2:4")
        self.assertEqual(json.loads(result.read_text()), [str(self.source), 2, 4, "0", 0, 0])
        # --at never guesses which suffix the user meant, even with a
        # shorter, existing sibling and another file that looks positioned.
        literal = self.source.with_name(self.source.name + ":1")
        shutil.copyfile(self.source, literal)
        (self.cwd / (literal.name + ":2:4")).touch()
        result.unlink()
        self.tty("--at", "2:4", "--", literal.name)
        self.assertEqual(json.loads(result.read_text()), [str(literal), 2, 4, "0", 0, 0])

    def test_at_requires_one_literal_file_and_a_positive_byte_position(self):
        for position in ("", "0:1", "2:", "2", "1:0", "-1:1", "1:2:3", "1:3|q", "2:2147483648"):
            with self.subTest(position=position):
                self.invoke("--at", position, "--", self.source.name, ok=False)
        for args in (["--host", "forge", self.source.name], ["--terminal", "."], ["."],
                     ["missing"], [self.source.name + ":1"], [self.source.name] * 2,
                     ["--here", self.source.name], ["--doctor"], ["--setup-debug"]):
            with self.subTest(args=args):
                self.invoke("--at", "1:1", *args, ok=False)

    def test_host_uses_exact_path_and_one_based_position(self):
        for host in HOSTS:
            argv, cwd, env = self.invoke("--host", host, self.source.name + ":2:4")
            self.assertEqual(argv, [str(self.bin / host), "--ide", "--", str(self.source)])
            self.assertEqual(cwd, str(self.cwd))
            self.assertEqual(env["JTERM_VIM9_VIMRC"], str(self.profile))
            self.assertNotIn(self.checkout.name, env["VIMINIT"])
            self.assertEqual(json.loads(env["JVIDE_OPEN_AT"]), [str(self.source), 2, 4])
        self.env["TERM_PROGRAM"] = "ember-kitty"
        self.assertEqual(self.invoke(".")[0][0], str(self.bin / "ember"))
        self.env["JVIDE_HOST"] = "frost"
        self.assertEqual(self.invoke(".")[0][0], str(self.bin / "frost"))
        self.env["JVIDE_HOST"] = "bad"
        self.invoke(".", ok=False)

    def test_prepared_host_uses_child_local_profile_and_workspace_is_explicit(self):
        local = self.checkout / "target/terminals/forge/current/forge"
        self.probe(local)
        self.env["VIMINIT"] = "user setting"
        self.env["JVIDE_OPEN_AT"] = "stale"
        argv, _, env = self.invoke("--workspace", ".")
        self.assertEqual(argv, [str(local), str(self.cwd)])
        self.assertEqual(env, {"JTERM_VIM9_VIMRC": str(self.profile),
                               "VIMINIT": "user setting", "JVIDE_OPEN_AT": None})
        self.invoke("--workspace", str(self.source), ok=False)
        self.invoke("--workspace", "--here", ok=False)

    def test_setup_debug_is_opt_in_and_does_not_replace_a_user_environment(self):
        target = self.checkout / "target/debugpy"
        self.invoke("--setup-debug", str(self.source), ok=False)
        self.assertFalse(target.exists())
        self.invoke("--doctor", "--setup-debug", ok=False)
        target.mkdir(parents=True)
        marker = target / "keep"
        marker.write_text("personal")
        self.invoke("--setup-debug", ok=False)
        self.assertEqual(marker.read_text(), "personal")
        self.assertFalse((target / ".jvide-managed").exists())
        self.assertFalse((target / "bin/python").exists())

    def test_existing_colon_names_win_and_numbers_cannot_be_commands(self):
        literal = self.cwd / "src:10"
        literal.touch()
        for value, expected in (("src:10", None), ("src:10:2", [str(literal), 2, 1])):
            argv, _, env = self.invoke(value)
            self.assertEqual(argv[-1], str(literal))
            self.assertEqual(json.loads(env["JVIDE_OPEN_AT"]) if expected else env["JVIDE_OPEN_AT"], expected)
        for suffix in (":0", ":99999999999", ":5:0", ":1:2147483648"):
            self.invoke(self.source.name + suffix, ok=False)
        self.invoke("newline\nfile", ok=False)
        for raw in ("+quit", "--foo", "file:2", "src:10:1"):
            argv, _, env = self.invoke("--literal", "--", raw)
            self.assertEqual(argv[-2:], ["--", str(self.cwd / raw)])
            self.assertIsNone(env["JVIDE_OPEN_AT"])
        argv, _, _ = self.invoke("--here", self.source.name + ":2:4")
        self.assertEqual(argv[1:], ["-N", "-u", str(self.profile), "+call cursor(2, 4)",
                                    "+normal! zvzz", "--", str(self.source)])

    def test_vim_receives_location_once_and_drops_bootstrap_variables(self):
        vim = os.getenv("VIM9_TEST_VIM") or shutil.which("vim")
        result = self.cwd / "out"
        env = {**self.env, "JTERM_VIM9_VIMRC": str(ROOT / ".vimrc"),
               "VIMRC_SKIP_PLUGINS": "1", "VIMRC_SKIP_UPDATE_CHECK": "1",
               "PATH": os.environ["PATH"], "RESULT": str(result),
               "VIMINIT": "execute 'source ' . fnameescape($JTERM_VIM9_VIMRC)"}
        env.pop("DISPLAY", None)
        for point, expected in (
                ([str(self.source), 2, 4], [2, 4]),
                ([str(self.source), 2, 5], [2, 4]),
                ([str(self.source), 4, 1], [1, 1]),
                (["/wrong", 2, 4], [1, 1]),
                (["ignored", "2 | quit", 1], [1, 1])):
            env["JVIDE_OPEN_AT"] = json.dumps(point)
            result.unlink(missing_ok=True)
            check = ("call writefile([json_encode([line('.'), col('.'), "
                     "exists('$JVIDE_OPEN_AT'), exists('$JTERM_VIM9_VIMRC'), exists('$VIMINIT')])], $RESULT)")
            proc = subprocess.run([vim, "-N", "-i", "NONE", "-n", "-es", "-u", str(ROOT / ".vimrc"),
                                   "+call cursor(1, 1)", "+doautocmd VimEnter", "+" + check, "+qa!", "--", str(self.source)],
                                  cwd=self.cwd, env=env, timeout=12, capture_output=True, check=False)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(json.loads(result.read_text()), [*expected, 0, 0, 0])


if __name__ == "__main__":
    unittest.main()
