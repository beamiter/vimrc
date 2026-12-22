#!/usr/bin/env python3
"""Optional offline check: python3 -B test/real_test_runners.py go cargo jest vitest

List just the runners to test. Set VIMRC_TEST_GO, VIMRC_TEST_CARGO,
VIMRC_TEST_JEST or VIMRC_TEST_VITEST to override an executable on PATH.
"""

import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

VIMRC = Path(__file__).resolve().parents[1] / ".vimrc"
JS = """describe('other', () => {
  test('price $5 + [x]?', () => { throw Error('wrong suite') })
})
describe('api(v1)', () => {
  test('price $5 + [x]?', () => {
    expect(1).toBe(2)
  })
})
"""
CASES = {
    "go": (["test"], "go.mod", "module example\n\ngo 1.21\n", "pkg/calc_test.go", 5, """package pkg
import "testing"
func TestOther(t *testing.T) { t.Fatal("wrong test") }
func TestFailing(t *testing.T) {
    t.Fatal("expected failure")
}
"""),
    "cargo": (["test", "--offline"], "Cargo.toml",
              '[package]\nname="demo"\nversion="0.0.1"\nedition="2021"\n', "src/lib.rs", 5, """mod other { #[test] fn failing() { panic!("wrong test") } }
mod api {
  mod nested {
    #[test] fn failing() {
      assert_eq!(1, 2);
    }
  }
}
"""),
    "jest": (["--runInBand", "--no-colors"], "package.json", "{}", "ui/sample price.test.js", 6, JS),
    "vitest": (["run", "--globals", "--no-color"], "package.json", "{}", "ui/sample price.test.js", 6, JS),
}
SCRIPT = """vim9script
set nomore
g:vimrc_tests = {}
g:vimrc_tests[getcwd()] = json_decode($RUN_CONFIG)
execute 'edit ' .. fnameescape($SOURCE)
cursor(str2nr($ROW), 1)
VimrcTestNearest
while g:VimrcTaskState().running
  sleep 10m
endwhile
assert_equal('failed', g:VimrcTaskState().phase)
cursor(1, 1)
VimrcTestNext
assert_equal([$SOURCE, str2nr($ROW)], [expand('%:p'), line('.')])
VimrcTestResults
assert_equal([[$SOURCE, str2nr($ROW)]],
  mapnew(getqflist(), (_, item) => [fnamemodify(bufname(item.bufnr), ':p'), item.lnum]))
if !empty(v:errors)
  silent! VimrcTaskLog
  writefile(v:errors + getline(1, '$'), '/dev/stderr')
  cquit 1
endif
qall!
"""


def check(name, root):
    exe = shutil.which(os.environ.get("VIMRC_TEST_" + name.upper(), name))
    if not exe:
        raise SystemExit(f"Missing {name} executable")
    args, manifest, config, relative, row, text = CASES[name]
    project = root / "test project"
    source = project / relative
    source.parent.mkdir(parents=True)
    source.write_text(text, encoding="utf-8")
    if name in ("jest", "vitest"):
        duplicate = source.parent / "other" / relative
        duplicate.parent.mkdir(parents=True)
        duplicate.write_text(text, encoding="utf-8")
    (project / manifest).write_text(config, encoding="utf-8")
    script = root / "check.vim"
    script.write_text(SCRIPT, encoding="utf-8")
    env = dict(os.environ, SOURCE=str(source), ROW=str(row), VIMRC_SKIP_PLUGINS="1",
               VIMRC_SKIP_UPDATE_CHECK="1", XDG_STATE_HOME=str(root / "state"),
               RUN_CONFIG=json.dumps({name: [str(Path(exe).absolute()), *args]}))
    env.setdefault("CARGO_HOME", str(Path.home() / ".cargo"))
    env.setdefault("RUSTUP_HOME", str(Path.home() / ".rustup"))
    env["HOME"] = str(root)
    subprocess.run(["vim", "-Nu", str(VIMRC), "-n", "-i", "NONE", "-es", "-S", str(script)],
                   env=env, cwd=project, check=True, timeout=120)
    print(f"{name} OK", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runners", nargs="+", choices=CASES)
    for runner in parser.parse_args().runners:
        with tempfile.TemporaryDirectory() as tmp:
            check(runner, Path(tmp).resolve())
