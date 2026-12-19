#!/usr/bin/env python3
"""Real shell-agent byte snapshots and optimistic conflict checks (no SSH)."""
import base64
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor

agent = Path(__file__).resolve().parent.parent / 'bin/simpleremote-agent.sh'

def exchange(proc, ident, op, payload):
    proc.stdin.write(str(ident).encode() + b'\t' + op.encode() + b'\t' + base64.b64encode(payload) + b'\n')
    proc.stdin.flush()
    reply = proc.stdout.readline().rstrip(b'\n').split(b'\t', 2)
    assert reply[0] == str(ident).encode(), reply
    return reply[1], base64.b64decode(reply[2])

with tempfile.TemporaryDirectory(prefix='simpleremote-snapshot-') as tmp:
    path = Path(tmp) / 'data'
    proc = subprocess.Popen(['sh', str(agent)], env={**os.environ, 'TMPDIR': tmp}, stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        for i, content in enumerate([b'', b'abc', b'a\r\nb\r\n', b'\0\xff\n\x80', b'x\n\n']):
            path.write_bytes(content)
            path.chmod(0o700)
            status, data = exchange(proc, i * 10, 'read-snapshot', os.fsencode(path))
            assert status == b'ok', data
            token, encoded = data.split(b'\t', 1)
            assert token.decode() == hashlib.sha256(content).hexdigest()
            assert base64.b64decode(encoded) == content
            updated = content + b'\x00new'
            status, saved = exchange(proc, i * 10 + 1, 'write-checked', os.fsencode(path) + b'\t' + token + b'\t' + base64.b64encode(updated))
            assert status == b'ok', saved
            assert saved.decode() == hashlib.sha256(updated).hexdigest()
            assert path.read_bytes() == updated
            assert path.stat().st_mode & 0o777 == 0o700
            status, _ = exchange(proc, i * 10 + 2, 'write-checked', os.fsencode(path) + b'\t' + token + b'\t' + base64.b64encode(b'stale'))
            assert status == b'error'
            assert path.read_bytes() == updated
            path.unlink()
            status, _ = exchange(proc, i * 10 + 3, 'write-checked', os.fsencode(path) + b'\t' + saved + b'\t' + base64.b64encode(b'recreate'))
            assert status == b'error'
            assert not path.exists()
            assert not list(Path(tmp).glob('.simpleremote.*'))
        # The limit applies to snapshot bytes before hashing/base64, including
        # a source that grew after a caller's earlier size probe.
        for i, content in enumerate([b'', b'a', b'abc', b'\x00\xff\n\x80', b'a\r\nb\r\n']):
            path.write_bytes(content)
            limit = max(1, len(content))
            status, data = exchange(proc, 100 + i, 'read-snapshot-limited', str(limit).encode() + b'\t' + os.fsencode(path))
            assert status == b'ok', data
            token, encoded = data.split(b'\t', 1)
            assert base64.b64decode(encoded) == content
            assert token.decode() == hashlib.sha256(content).hexdigest()
            path.write_bytes(content + b'x' * (limit + 1))
            status, data = exchange(proc, 200 + i, 'read-snapshot-limited', str(limit).encode() + b'\t' + os.fsencode(path))
            assert status == b'error' and b'exceeds byte limit' in data, data
            assert len(data) < 512  # Never return the truncated prefix as success.
        for i, limit in enumerate([b'0', b'-1', b'abc', b'01', b'2147483647', b'9' * 100]):
            status, data = exchange(proc, 300 + i, 'read-snapshot-limited', limit + b'\t' + os.fsencode(path))
            assert status == b'error', data
        assert not list(Path(tmp).glob('simpleremote-snapshot.*'))
        proc.stdin.close()
        assert proc.wait(timeout=3) == 0
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
    # A host without head -c must fail closed, not fall back to unbounded read.
    bindir = Path(tmp) / 'bin'
    bindir.mkdir()
    head = bindir / 'head'
    head.write_text('#!/bin/sh\nexit 1\n')
    head.chmod(0o700)
    proc = subprocess.Popen(['sh', str(agent)], env={**os.environ, 'TMPDIR': tmp,
        'PATH': str(bindir) + os.pathsep + os.environ['PATH']},
        stdin=subprocess.PIPE, stdout=subprocess.PIPE)
    try:
        path.write_bytes(b'small')
        status, data = exchange(proc, 400, 'read-snapshot-limited', b'10\t' + os.fsencode(path))
        assert status == b'error' and b'head -c required' in data
        assert not list(Path(tmp).glob('simpleremote-snapshot.*'))
        status, data = exchange(proc, 401, 'read-snapshot', os.fsencode(path))
        assert status == b'ok'  # Explicit unlimited operation remains available.
        assert base64.b64decode(data.split(b'\t', 1)[1]) == b'small'
        proc.stdin.close()
        assert proc.wait(timeout=3) == 0
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()

def simultaneous_saves(root):
    """Hold the first rename after its final check while four agents race it."""
    import fcntl
    path = root / 'same source'
    path.write_bytes(b'original')
    token = hashlib.sha256(b'original').hexdigest().encode()
    helper = root / 'mv'
    helper.write_text("""#!/bin/sh
if [ "$CLIENT" = 0 ]; then
    touch "$TMPDIR/committing"
    while [ ! -e "$TMPDIR/release" ]; do sleep 0.02; done
fi
exec "$ORIGINAL_MV" "$@"
""")
    helper.chmod(0o700)
    agents = []

    def save(index):
        body = os.fsencode(path) + b'\t' + token + b'\t' + base64.b64encode(str(index).encode())
        return exchange(agents[index], index, 'write-checked', body)

    try:
        for i in range(5):
            env = dict(os.environ, TMPDIR=str(root), CLIENT=str(i), ORIGINAL_MV=shutil.which('mv'),
                       PATH=str(root) + os.pathsep + os.environ['PATH'])
            agents.append(subprocess.Popen(['sh', str(agent)], env=env, stdin=subprocess.PIPE,
                                           stdout=subprocess.PIPE))
        with ThreadPoolExecutor(max_workers=5) as executor:
            first = executor.submit(save, 0)
            try:
                for _ in range(500):
                    if (root / 'committing').exists():
                        break
                    time.sleep(0.01)
                assert (root / 'committing').exists()
                # The directory, unlike the file being replaced, retains a
                # stable inode while other writers open their descriptors.
                directory = os.open(root, os.O_RDONLY)
                try:
                    try:
                        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    except BlockingIOError:
                        pass
                    else:
                        raise AssertionError('rename ran outside the directory lock')
                finally:
                    os.close(directory)
                others = [executor.submit(save, i) for i in range(1, 5)]
            finally:
                (root / 'release').touch()
            assert first.result(timeout=8)[0] == b'ok'
            for other in others:
                status, error = other.result(timeout=8)
                assert status == b'error' and (b'changed' in error or b'cannot lock' in error), error
        assert path.read_bytes() == b'0'
        assert not list(root.glob('.simpleremote.*'))
        # Neither a rejected nor a successful save leaves the lock held.
        token = hashlib.sha256(b'0').hexdigest().encode()
        assert save(4)[0] == b'ok'
        assert path.read_bytes() == b'4'
    finally:
        (root / 'release').touch()
        for proc in agents:
            proc.stdin.close()
            proc.wait(timeout=5)


if shutil.which('flock'):
    with tempfile.TemporaryDirectory(prefix='simpleremote concurrent ') as directory:
        simultaneous_saves(Path(directory))
    print('concurrent checked saves: five agents, one commit')
print('conditional_save: ok')
