#!/usr/bin/env python3
"""Run macOS verification operations against the owned, signed app."""
import argparse
import json
import os
from pathlib import Path
import signal
import subprocess
import sys

sys.dont_write_bytecode = True
import session

SOURCES = [Path(__file__).with_suffix('.swift'),
           session.ROOT / 'Packages/KoechoKit/Sources/KoechoCore/HotkeyConfig.swift']


def build_tool():
    binary = session.SCRATCH / 'ui'
    if not binary.exists() or any(source.stat().st_mtime_ns > binary.stat().st_mtime_ns for source in SOURCES):
        subprocess.run(['xcrun', 'swiftc', '-module-cache-path', str(session.SCRATCH / 'ModuleCache'),
                        *map(str, SOURCES), '-o', str(binary)], check=True, timeout=60)
    return str(binary)


def with_clipboard(binary, text, command, timeout):
    with subprocess.Popen([binary, 'clipboard', text], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True, start_new_session=True) as keeper:
        try:
            if keeper.stdout.readline().strip() != 'Clipboard fixture ready':
                raise RuntimeError('Clipboard fixture did not start')
            print('Clipboard fixture ready', flush=True)
            with subprocess.Popen(command, start_new_session=True) as check:
                try:
                    status = check.wait(timeout=timeout)
                except (subprocess.TimeoutExpired, KeyboardInterrupt):
                    try:
                        os.killpg(check.pid, signal.SIGKILL)
                    except ProcessLookupError:
                        pass
                    check.wait()
                    raise
                if status:
                    raise subprocess.CalledProcessError(status, command)
        finally:
            keeper.stdin.close()
            print(keeper.stdout.read().rstrip(), flush=True)
            if keeper.wait() != 0:
                raise RuntimeError('Clipboard fixture failed')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--run', required=True)
    actions = parser.add_subparsers(dest='action', required=True)
    for name in ('build', 'state', 'hotkeys', 'body'):
        actions.add_parser(name)
    menu = actions.add_parser('menu')
    menu.add_argument('item', choices=['list', 'settings', 'panel', 'cancel', 'quit'])
    keys = actions.add_parser('key')
    keys.add_argument('key', choices=['right-shift', 'text', 'confirm', 'escape'])
    keys.add_argument('text', nargs='?')
    clipboard = actions.add_parser('clipboard')
    clipboard.add_argument('--timeout', type=int, default=30)
    clipboard.add_argument('value')
    clipboard.add_argument('--command', required=True, nargs=argparse.REMAINDER)
    equals = actions.add_parser('clipboard-equals')
    equals.add_argument('value')
    args = parser.parse_args()
    if Path(args.run).name != args.run or args.run in ('', '.', '..'):
        parser.error('Use a single run directory name')
    if args.action == 'key' and (args.key == 'text') != bool(args.text):
        parser.error('Supply nonempty text only with key text')
    if args.action == 'clipboard' and (not args.command or not (0 < args.timeout <= 120)):
        parser.error('Supply a command and a timeout from 1 to 120 seconds')

    session.require_owner(args.run)
    binary = build_tool()
    if args.action == 'build':
        return
    if args.action == 'hotkeys':
        subprocess.run([binary, 'hotkeys', session.BUNDLE], check=True, timeout=5)
        return
    if args.action == 'clipboard-equals':
        subprocess.run([binary, 'clipboard-equals', args.value], check=True, timeout=5)
        return

    state = json.loads((session.ROOT / '.tmp/verification/verify-koecho' / args.run / 'session.json').read_text())
    pid, _ = session.owned_process(state)
    if args.action == 'clipboard':
        with_clipboard(binary, args.value, args.command, args.timeout)
        return

    command = [binary, pid, str(session.APP), session.BUNDLE, args.action]
    if args.action == 'menu':
        command.append(args.item)
    if args.action == 'key':
        command.append(args.key)
        if args.text is not None:
            command.append(args.text)
    subprocess.run(command, check=True, timeout=12)


if __name__ == '__main__':
    try:
        main()
    except (AssertionError, OSError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
