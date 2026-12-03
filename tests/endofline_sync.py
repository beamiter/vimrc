#!/usr/bin/env python3
"""Drive actual OptionSet and edit events through Vim's terminal main loop."""

import fcntl
import json
import os
from pathlib import Path
import pty
import select
import shutil
import struct
import subprocess
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parent.parent
VIM = os.environ.get('VIM_TEST_BIN') or shutil.which('vim')
DAEMON = ROOT / 'target/debug/ts-hl-daemon'
assert VIM and DAEMON.is_file(), 'build the daemon and provide full Vim first'


def vim_quote(path):
    return "'" + str(path).replace("'", "''") + "'"


with tempfile.TemporaryDirectory(prefix='treesitter-eol-') as work:
    tmp = Path(work)
    log = tmp / 'sync.log'
    state = tmp / 'state.json'
    marker = tmp / 'done'
    src = tmp / 'witness.rs'
    src.write_bytes(b'fn baseline() {}\n')
    setup = tmp / 'setup.vim'
    setup.write_text(fr"""set nocompatible nomore hidden noswapfile
set shortmess+=I
let g:simpletreesitter_auto_enable_filetypes = []
let g:simpletreesitter_debounce = 20
let g:simpletreesitter_debug = 1
let g:simpletreesitter_log_file = {vim_quote(log)}
let g:simpletreesitter_daemon_path = {vim_quote(DAEMON)}
execute 'set runtimepath^=' . fnameescape({vim_quote(ROOT)})
runtime plugin/simpletreesitter.vim
function! Record() abort
  let l:b = bufnr()
  let l:id = getscriptinfo({{'name': 'autoload/simpletreesitter.vim'}})[0].sid
  let l:s = getscriptinfo({{'sid': l:id}})[0].variables
  let l:vars = {{'tick': b:changedtick, 'eol': &l:endofline,
        \ 'lines': getline(1, '$'), 'busy': get(l:s.s_inflight_sync, l:b, 0),
        \ 'ack': get(l:s.s_sent_revisions, l:b, -1),
        \ 'props': filter(prop_list(line('$')), 'v:val.type =~# "^SimpleTreeSitter_"')}}
  call writefile([json_encode(l:vars)], {vim_quote(state)})
endfunction
""")

    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', 24, 100, 0, 0))
    proc = subprocess.Popen(
        [VIM, '-Nu', 'NONE', '-n', '-i', 'NONE', '-S', str(setup)],
        cwd=ROOT, env=dict(os.environ, TERM='xterm-256color'),
        stdin=slave, stdout=slave, stderr=slave,
    )
    os.close(slave)
    terminal = bytearray()

    def pump():
        if select.select([master], [], [], .02)[0]:
            try:
                terminal.extend(os.read(master, 65536))
            except OSError:
                pass

    def command(text):
        marker.unlink(missing_ok=True)
        payload = ':' + text + " | call writefile(['ok'], " + vim_quote(marker) + ")\r"
        os.write(master, payload.encode())
        deadline = time.monotonic() + 10
        while not marker.exists():
            pump()
            assert proc.poll() is None and time.monotonic() < deadline, f'Vim command stalled: {text}'

    def settled(eol, props=False):
        deadline = time.monotonic() + 10
        while True:
            command('call Record()')
            d = json.loads(state.read_text())
            if (d['eol'] == eol and not d['busy'] and d['ack'] == 2 * d['tick'] + eol
                    and (not props or any(p['type'].endswith('_TSFunction') for p in d['props']))):
                return d
            assert time.monotonic() < deadline, f'no synchronized snapshot: {d}'
            pump()

    def count(op):
        return sum(f'Sent {op} for buffer ' in line for line in log.read_text().splitlines())

    try:
        command(f'execute "edit " . fnameescape({vim_quote(src)}) | setlocal filetype=rust')
        command('call simpletreesitter#Enable()')
        base = settled(1, props=True)
        initial = count('set_text')

        # These are commands typed after startup, not synthetic :doautocmds.
        command('setlocal noendofline')
        no_eol = settled(0)
        assert no_eol['tick'] == base['tick'] and no_eol['ack'] != base['ack']
        assert count('set_text') == initial + 1
        command('setlocal endofline')
        eol = settled(1)
        assert eol['tick'] == base['tick'] and eol['ack'] == base['ack']
        assert count('set_text') == initial + 2

        # Force one whole snapshot, whose bytes equal the prior one despite
        # its extra logical empty row. Turn deltas back on and edit that row.
        command('let g:simpletreesitter_incremental_sync = 0 | setlocal noendofline | call append(1, "")')
        two = settled(0)
        assert two['lines'] == ['fn baseline() {}', '']
        whole = count('set_text')
        assert whole == initial + 3
        command('let g:simpletreesitter_incremental_sync = 1 | call setline(2, "fn added() {}")')
        edited = settled(0, props=True)
        assert edited['lines'] == ['fn baseline() {}', 'fn added() {}']
        assert count('edit_lines') == 1
        assert count('set_text') == whole, 'the blank tail edit fell back to a full sync'
        assert 'edit_lines mismatch' not in log.read_text()
        print('Vim OptionSet + native daemon: 2 EOL-only revisions and 1 tail edit without resync')
    except BaseException:
        print(terminal.decode(errors='replace')[-4000:])
        if log.exists():
            print(log.read_text())
        raise
    finally:
        os.close(master)
        if proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
