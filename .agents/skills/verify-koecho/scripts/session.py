#!/usr/bin/env python3
import argparse
from contextlib import suppress
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import signal
import shutil
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[4]
sys.path.insert(0, str(ROOT / 'scripts'))
from process_listing import ps_output

SCRATCH = ROOT / '.tmp/verify-koecho'
APP = SCRATCH / 'DerivedData/Build/Products/Debug/Koecho.app'
EXE = APP / 'Contents/MacOS/Koecho'
BUNDLE = 'com.ryotapoi.Koecho.Verification'
IDENTITY = '85B7C4380400A535BE172DF27D367F6282068BE5'
ARGS = [f'PRODUCT_BUNDLE_IDENTIFIER={BUNDLE}', 'INFOPLIST_KEY_CFBundleName=Koecho Verification', 'INFOPLIST_KEY_CFBundleDisplayName=Koecho Verification',
        'CODE_SIGN_STYLE=Manual', 'DEVELOPMENT_TEAM=5AGP9L4RNN',
        f'CODE_SIGN_IDENTITY={IDENTITY}']

def call(*args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT).strip()

def processes():
    rows = {}
    listing = ps_output('pid=,lstart=,command=', stderr=subprocess.STDOUT)
    for row in listing.splitlines():
        parts = row.split(None, 6)
        if len(parts) == 7 and (parts[6] == str(EXE) or parts[6].startswith(str(EXE) + ' ')):
            rows[parts[0]] = {'started': ' '.join(parts[1:6]), 'command': parts[6]}
    return rows

def identity():
    with (APP / 'Contents/Info.plist').open('rb') as f:
        info = plistlib.load(f)
    assert info['CFBundleIdentifier'] == BUNDLE, 'Unexpected bundle ID'
    assert info['CFBundleExecutable'] == EXE.name, 'Unexpected executable'
    assert info.get('CFBundleDisplayName') == 'Koecho Verification', 'Unexpected display name'
    call('/usr/bin/codesign', '--verify', '--strict', '-R',
         '=certificate leaf = H"' + IDENTITY + '"', str(APP))
    signature = call('/usr/bin/codesign', '-d', '-r-', '--verbose=4', str(APP))
    assert 'TeamIdentifier=5AGP9L4RNN' in signature, 'Unexpected signing team'
    assert 'Authority=Developer ID Application: Ryota Kurosaki (5AGP9L4RNN)' in signature, 'Unexpected signing authority'
    requirement = next(line for line in signature.splitlines() if line.startswith('designated =>'))
    return {'bundle_id': BUNDLE, 'app': str(APP), 'requirement': requirement, 'signature': signature,
            'executable_sha256': hashlib.sha256(EXE.read_bytes()).hexdigest()}

def require_owner(run):
    marker = SCRATCH / 'owner.json'
    assert marker.exists() and json.loads(marker.read_text())['run'] == run, 'Scratch belongs to another run'

def save_state(path, state, *, exclusive=False):
    with tempfile.TemporaryDirectory(dir=path.parent) as staging:
        pending = Path(staging) / path.name
        pending.write_text(json.dumps(state, indent=2))
        if exclusive:
            os.link(pending, path)
        else:
            pending.replace(path)

def stop_owned_processes(owned):
    current = processes()
    for pid, process in owned.items():
        if current.get(pid) == process:
            with suppress(ProcessLookupError):
                os.kill(int(pid), signal.SIGTERM)
    deadline = time.monotonic() + 5
    while any(pid in processes() for pid in owned) and time.monotonic() < deadline:
        time.sleep(.1)

def cleanup_scratch(run, owned, evidence, *, remove_build):
    marker = SCRATCH / 'owner.json'
    assert marker.exists(), 'Scratch belongs to another run'
    with marker.open() as file:
        fcntl.flock(file.fileno(), fcntl.LOCK_EX)
        assert os.path.samestat(os.fstat(file.fileno()), marker.stat()), 'Scratch owner changed during cleanup'
        try:
            owner = json.load(file)
        except json.JSONDecodeError:
            remove_build = False
            outcome = 'unreadable owner record released'
        else:
            assert owner['run'] == run, 'Scratch belongs to another run'
            stop_owned_processes(owned)
            outcome = 'owned process stopped'

        remaining = processes()
        assert not remaining, f'Verification process remains at fixed path: {remaining}'
        evidence.mkdir(parents=True, exist_ok=True)
        if remove_build:
            shutil.rmtree(SCRATCH)
        else:
            marker.unlink()
    return f'{outcome}; evidence, preferences and TCC retained'

def owned_process(state):
    current = processes()
    assert 'identity' in state, 'Identification incomplete: adopt did not verify the app signature'
    ident = identity()
    assert current == state['owned'] and len(current) == 1, 'Owned process absent or replaced'
    assert ident['requirement'] == state['identity']['requirement'], 'Signing requirement changed'
    assert ident['executable_sha256'] == state['identity']['executable_sha256'], 'Executable replaced'
    return next(iter(current)), ident

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=['plan', 'prepare', 'prepare-build', 'adopt', 'doctor', 'cleanup'])
    parser.add_argument('--run', default='')
    parser.add_argument('--remove-build', action='store_true')
    ns = parser.parse_args()
    if ns.action == 'plan':
        print(json.dumps({'defaults': {'projectPath': str(ROOT / 'Koecho.xcodeproj'),
              'scheme': 'Koecho', 'configuration': 'Debug', 'derivedDataPath': str(SCRATCH / 'DerivedData'),
              }, 'extraArgs': ARGS, 'launchArgs': ['-voiceInputMode', 'off'],
              'app': str(APP)}, indent=2)); return
    assert ns.run and Path(ns.run).name == ns.run and ns.run not in ('.', '..'), 'Use a single run directory name'
    evidence = ROOT / '.tmp/verification/verify-koecho' / ns.run
    state_file = evidence / 'session.json'
    if ns.action in ('prepare', 'prepare-build'):
        assert not processes(), 'Fixed verification app already running; do not adopt it'
        evidence.mkdir(parents=True, exist_ok=False)
        SCRATCH.mkdir(parents=True, exist_ok=True)
        marker = SCRATCH / 'owner.json'
        assert not marker.exists(), 'Another run owns the fixed build; clean up that run first'
        state = {'owned': {}, 'prepared_at': time.time(),
                 'build_only': ns.action == 'prepare-build'}
        save_state(state_file, state)
        save_state(marker, {'run': ns.run, 'root': str(ROOT)}, exclusive=True)
        print(evidence); return
    had_session = True
    try:
        state = json.loads(state_file.read_text())
    except FileNotFoundError:
        if ns.action != 'cleanup':
            raise
        had_session = False
        state = {'owned': {}}
    if ns.action == 'adopt':
        require_owner(ns.run)
        assert not state.get('build_only'), 'Build-only run cannot adopt a process'
        current = processes()
        assert not state['owned'], 'Run already has an owned process'
        assert len(current) == 1, 'Expected one newly launched verification process'
        process = next(iter(current.values()))
        launched = time.mktime(time.strptime(process['started'], '%a %b %d %H:%M:%S %Y'))
        earliest_start = state['launch']['requested_at'] if 'launch' in state else state['prepared_at']
        assert launched >= int(earliest_start), 'Process predates the launch request or preparation'
        state['owned'] = current
        save_state(state_file, state)
        state['identity'] = identity()
        save_state(state_file, state)
    elif ns.action == 'doctor':
        require_owner(ns.run)
        pid, ident = owned_process(state)
        print(json.dumps({'identity': ident, 'processes': {pid: state['owned'][pid]},
              'readiness': 'process-only; UI and permissions must be observed separately'}, indent=2)); return
    elif ns.action == 'cleanup':
        state.pop('cleanup', None)
        state.pop('build_retained', None)
        try:
            outcome = cleanup_scratch(ns.run, state['owned'], evidence,
                                      remove_build=ns.remove_build)
        except Exception as error:
            if had_session:
                state['cleanup_error'] = str(error)
                save_state(state_file, state)
            raise
        state.pop('cleanup_error', None)
        state['cleanup'] = outcome
        state['build_retained'] = SCRATCH.exists()
        save_state(state_file, state)
    print(json.dumps(state, indent=2))

if __name__ == '__main__':
    main()
