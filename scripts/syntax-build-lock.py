#!/usr/bin/env python3
"""Hold a kernel-managed lock while a native syntax build runs."""
from pathlib import Path
import fcntl
import os
import subprocess
import sys

root = Path(__file__).resolve().parents[1]
architecture = sys.argv[1]
if architecture not in ('arm64', 'x86_64'):
    raise SystemExit('Unsupported syntax architecture')
output = root / '.build' / ('syntax-' + architecture)
output.mkdir(parents=True, exist_ok=True)
with (output / 'build.flock').open('a') as lock:
    fcntl.flock(lock, fcntl.LOCK_EX)
    environment = dict(os.environ, MACPAD_SYNTAX_LOCK_HELD=architecture)
    # The child also retains the descriptor if this wrapper is interrupted.
    result = subprocess.run(['bash', str(root / 'scripts/build-syntax.sh'), architecture],
                            env=environment, pass_fds=(lock.fileno(),))
raise SystemExit(result.returncode)
