"""Supply terminal stdin for Ex-mode tests that exercise Vim's input()."""
import os
import pty
import subprocess
import sys


if __name__ == '__main__':
    master, slave = pty.openpty()
    try:
        command = ['vim', '-N', '-u', 'NONE', '-n', '-i', 'NONE', '-es', '-S', sys.argv[1]]
        raise SystemExit(subprocess.call(command, stdin=slave, timeout=30))
    finally:
        os.close(slave)
        os.close(master)
