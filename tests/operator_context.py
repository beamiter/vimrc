#!/usr/bin/env python3
"""Real operator-pending input, including edits made by Vim timers."""
import os
from pathlib import Path
import pty
import select
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]


def run_case(kind):
    with tempfile.TemporaryDirectory() as tmp:
        tmp = Path(tmp)
        ready, result = tmp / 'ready', tmp / 'result'
        mutation = {
            'text': "call setline(1, 'changed')",
            'forced': "call setline(1, 'changed')",
            'buffer': "enew!\nsetlocal commentstring=#\\ %s\ncall setline(1, ['other', 'buffer'])",
            'window': "split",
            'normal': '" no context change',
        }[kind]
        script = tmp / 'test.vim'
        script.write_text(f"""set nocompatible
set nomore notimeout
execute 'set rtp^=' .. fnameescape('{str(ROOT).replace("'", "''")}')
runtime plugin/simplecomment.vim
nmap Q <Plug>(simplecomment-operator)
setlocal commentstring=#\\ %s
call setline(1, ['alpha', 'beta', 'gamma', 'delta'])
func Tick(id)
  if mode(1) ==# 'no'
    {mutation}
    call writefile(['ready'], '{ready}')
    call timer_stop(a:id)
  endif
endfunc
call timer_start(10, function('Tick'), {{'repeat': -1}})
""")
        master, slave = pty.openpty()
        process = subprocess.Popen(
            [os.environ.get('VIM', 'vim'), '-N', '-u', 'NONE', '-n', '-i', 'NONE', '-S', str(script)],
            stdin=slave, stdout=slave, stderr=slave,
            env={**os.environ, 'TERM': 'xterm'},
        )
        os.close(slave)

        def drain():
            if select.select([master], [], [], 0.02)[0]:
                try:
                    os.read(master, 65536)
                except OSError:
                    pass

        try:
            # A non-prefix mapping enters the real operator without depending
            # on gc/gcc mapping timeout timing.
            time.sleep(0.1)
            os.write(master, b'Q')
            deadline = time.monotonic() + 5
            while not ready.exists() and time.monotonic() < deadline:
                drain()
            assert ready.exists(), f'{kind}: did not enter operator pending'
            os.write(master, b'Vj' if kind == 'forced' else b'j')
            time.sleep(0.1)
            def snapshot():
                if result.exists():
                    result.unlink()
                os.write(master, f":call writefile(getline(1,'$'), '{result}.tmp') | call rename('{result}.tmp', '{result}')\r".encode())
                deadline = time.monotonic() + 5
                while not result.exists() and time.monotonic() < deadline:
                    drain()
                assert result.exists(), f'{kind}: snapshot did not return'
                return result.read_text().splitlines()

            expected = {
                'text': ['changed', 'beta', 'gamma', 'delta'],
                'forced': ['changed', 'beta', 'gamma', 'delta'],
                'buffer': ['other', 'buffer'],
                'window': ['alpha', 'beta', 'gamma', 'delta'],
                'normal': ['# alpha', '# beta', 'gamma', 'delta'],
            }[kind]
            assert snapshot() == expected, kind
            os.write(master, b'ggQj')
            time.sleep(0.1)
            toggled = ([line[2:] for line in expected[:2]] if kind == 'normal'
                       else ['# ' + line for line in expected[:2]]) + expected[2:]
            assert snapshot() == toggled, (kind, 'fresh operator')
            os.write(master, b'gg.')
            time.sleep(0.1)
            assert snapshot() == expected, (kind, 'repeat')
            # Escape must not leave a stale pending snapshot that suppresses
            # the previous successful operator's repeat after a later edit.
            os.write(master, b'Q\x1b')
            time.sleep(0.1)
            os.write(master, b":call setline(1, ['changed', 'tail'])\rgg.")
            time.sleep(0.1)
            assert snapshot()[:2] == ['# changed', '# tail'], (kind, 'escaped repeat')
            deadline = time.monotonic() + 5
            os.write(master, b':qa!\r')
            while process.poll() is None and time.monotonic() < deadline:
                drain()
            assert process.wait(timeout=2) == 0
        finally:
            if process.poll() is None:
                process.kill()
                process.wait()
            os.close(master)


for case in ('text', 'forced', 'buffer', 'window', 'normal'):
    run_case(case)
    print(f'operator context {case}: PASS')
