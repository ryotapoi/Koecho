#!/usr/bin/env python3
"""Observe or open windows in the owned, signed verification app."""
import argparse
import json
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode = True
import session

SOURCE = Path(__file__).with_suffix('.swift')


def build_tool():
    binary = session.SCRATCH / 'ui'
    if not binary.exists() or SOURCE.stat().st_mtime_ns > binary.stat().st_mtime_ns:
        subprocess.run(['xcrun', 'swiftc', '-parse-as-library',
                        '-module-cache-path', str(session.SCRATCH / 'ModuleCache'),
                        str(SOURCE), '-o', str(binary)], check=True, timeout=60)
    return str(binary)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run', required=True)
    actions = parser.add_subparsers(dest='action', required=True)
    actions.add_parser('state')
    menu = actions.add_parser('menu')
    menu.add_argument('item', choices=['list', 'settings', 'panel'])
    args = parser.parse_args()
    if Path(args.run).name != args.run or args.run in ('', '.', '..'):
        parser.error('Use a single run directory name')

    session.require_owner(args.run)
    state = json.loads((session.ROOT / '.tmp/verification/verify-koecho' / args.run / 'session.json').read_text())
    pid, _ = session.owned_process(state)
    command = [build_tool(), pid, str(session.APP), session.BUNDLE, args.action]
    if args.action == 'menu':
        command.append(args.item)
    subprocess.run(command, check=True, timeout=12)


if __name__ == '__main__':
    try:
        main()
    except (AssertionError, OSError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
