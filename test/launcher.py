#!/usr/bin/env python3
"""Exercise the real launcher with isolated argv probes and Vim."""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HOSTS = ("forge", "anvil", "ember", "frost", "aether")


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
print(json.dumps([sys.argv, os.getcwd(), {k:os.getenv(k) for k in
      ('JTERM_VIM9_VIMRC','VIMINIT','JVIDE_OPEN_AT')}]))
""")
        path.chmod(0o700)

    def invoke(self, *args, ok=True):
        proc = subprocess.run([self.link, *args], env=self.env, cwd=self.cwd,
                              text=True, capture_output=True, timeout=10, check=False)
        self.assertFalse((self.cwd / "BAD").exists())
        self.assertEqual(proc.returncode == 0, ok, proc.stderr)
        if ok:
            return json.loads(proc.stdout)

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
