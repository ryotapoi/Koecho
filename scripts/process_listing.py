import os
import subprocess


def ps_output(columns, *, stderr=None):
    return subprocess.check_output(
        ['/bin/ps', '-axo', columns],
        encoding='utf-8',
        stderr=stderr,
        env={**os.environ, 'LC_ALL': 'C.UTF-8'},
    )
