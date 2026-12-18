#!/usr/bin/env python3
"""Run Koecho's CLI gates with bounded execution and retained evidence."""
import argparse
from contextlib import suppress
import ctypes
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import uuid

from adr_references import check_adr_references
from comment_budget import comment_budget
from docs_links import check_docs_links
from process_listing import ps_output
from source_rules.check_python import RULE_ID as PYTHON_SOURCE_RULE
from surfaces import check_surfaces

ROOT = Path(__file__).resolve().parents[1]
XCODE_ACTIONS = ('check', 'build', 'strings', 'app-tests', 'app-list', 'history-ui-tests',
                 'package-tests', 'package-list', 'comment-budget')


def require_xcode_version():
    version_file = ROOT / '.xcode-version'
    try:
        version = version_file.read_text().removesuffix('\n')
    except OSError as error:
        raise SystemExit(f'Cannot read {version_file}: {error.strerror}') from None
    try:
        output = subprocess.check_output(['xcodebuild', '-version'], text=True, timeout=60)
    except (OSError, subprocess.SubprocessError) as error:
        raise SystemExit(f'Cannot determine Xcode version with xcodebuild -version: {error}') from None
    actual = output.partition('\n')[0]
    expected = f'Xcode {version}'
    if actual != expected:
        raise SystemExit(f'Expected {expected} from {version_file.name}, got {actual!r}. '
                         f'Select {expected} with DEVELOPER_DIR=/Applications/<app-name>.app/Contents/Developer '
                         '(use the installed app name).')


def save(path, value):
    path.write_text(json.dumps(value, indent=2) + '\n')


def processes():
    rows = ps_output('pid=,pgid=,lstart=,command=')
    result = {}
    for row in rows.splitlines():
        fields = row.split(None, 7)
        if len(fields) == 8:
            result[int(fields[0])] = {'group': int(fields[1]), 'started': ' '.join(fields[2:7]),
                                      'command': fields[7]}
    return result


def load_host_record(path, run_id=None, owned_path=None):
    record = json.loads(path.read_text())
    launch = str(uuid.UUID(record['launchID'])).upper()
    suite = 'com.ryotapoi.Koecho.hosted-tests-' + launch
    if (record.get('version') != 1 or record['launchID'] != launch
            or path.stem != launch or record['suiteName'] != suite
            or not isinstance(record['pid'], int) or record['pid'] <= 0
            or not record.get('started') or not record.get('command')
            or (run_id is not None and record.get('runID') != run_id)
            or (owned_path is not None and str(owned_path) not in record['command'])):
        raise ValueError('Ownership mismatch')
    return record


def recorded_hosts(directory, run_id, current):
    """Identify detached hosts by this run's launch records, never by a shared cache path."""
    owned = {}
    for path in directory.glob('*.json') if directory else []:
        try:
            record = load_host_record(path, run_id)
            process = current.get(record['pid'])
            if process and all(process[key] == record[key] for key in ('started', 'command')):
                owned[record['pid']] = process
        except (OSError, ValueError, KeyError, TypeError):
            # Invalid or incomplete records are reported by defaults recovery after exit.
            continue
    return owned


def cleanup_hosted_defaults(records, run_id=None, owned_path=None):
    """Recover exact launch records only, after the recorded host has stopped."""
    outcomes = []
    for path in records:
        outcome = {'record': str(path), 'success': False}
        try:
            record = load_host_record(path, run_id, owned_path)
            suite = record['suiteName']
            outcome['suite'] = suite
            # Refuse even a reused PID; recovery never stops processes itself.
            if record['pid'] in processes():
                raise RuntimeError('Recorded host PID is still present; stop and verify it first')
            def read_domain():
                result = subprocess.run(['/usr/bin/defaults', 'read', suite],
                                        capture_output=True, text=True, timeout=30)
                if result.returncode == 0:
                    return re.sub(r'\s', '', result.stdout) != '{}'
                if result.returncode == 1 and ('does not exist' in result.stderr
                        or f"Domain '{suite}' not found" in result.stderr):
                    return False
                raise RuntimeError('Cannot inspect domain: ' + result.stderr)
            present = read_domain()
            outcome['present_before'] = present
            outcome['app_cleanup'] = record.get('appCleanup') is True
            plist = Path.home() / 'Library/Preferences' / (suite + '.plist')
            outcome['plist_before'] = plist.exists()
            if present:
                deleted = subprocess.run(['/usr/bin/defaults', 'delete', suite],
                                         capture_output=True, text=True, timeout=30)
                if deleted.returncode != 0:
                    raise RuntimeError('Cannot delete domain: ' + deleted.stderr)
            # Foundation can leave an empty plist that defaults delete refuses to remove.
            if not read_domain() and plist.exists():
                plist.unlink()
            outcome['present_after'] = read_domain()
            outcome['plist_remaining'] = plist.exists()
            outcome['success'] = not (outcome['present_after'] or outcome['plist_remaining'])
            outcome['recovered_by_helper'] = (present or outcome['plist_before']) and outcome['success']
        except Exception as error:
            outcome['error'] = str(error)
        outcomes.append(outcome)
    return {'success': bool(outcomes) and all(o['success'] for o in outcomes), 'domains': outcomes}


def run_logged(command, evidence, timeout=600, owned_path=None, environment=None,
               hosted_records=None, run_id=None):
    """Identify residue by process group, launch records, or an exclusive output path."""
    before = processes()
    if owned_path and any(str(owned_path) in p['command'] for p in before.values()):
        raise RuntimeError('Output path is in use; do not touch another run')
    started = time.monotonic()
    timed_out = False
    interrupted = False
    with (evidence / 'build.log').open('w') as log:
        child = subprocess.Popen(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT,
                                 start_new_session=True, env=environment)
        try:
            child.wait(timeout=timeout)
        except (subprocess.TimeoutExpired, KeyboardInterrupt) as error:
            timed_out = isinstance(error, subprocess.TimeoutExpired)
            interrupted = not timed_out
        current = processes()
        hosts = recorded_hosts(hosted_records, run_id, current)
        residue = {pid: p for pid, p in current.items() if pid != os.getpid()
                   and (p['group'] == child.pid or
                        (pid not in before and pid in hosts) or
                        (pid not in before and owned_path and str(owned_path) in p['command']))}
        for pid, process in residue.items():
            if processes().get(pid) == process:
                with suppress(ProcessLookupError):
                    os.kill(pid, signal.SIGTERM)
        deadline = time.monotonic() + 5
        while any(processes().get(pid) == p for pid, p in residue.items()) and time.monotonic() < deadline:
            time.sleep(.1)
        for pid, process in residue.items():
            if processes().get(pid) == process:
                with suppress(ProcessLookupError):
                    os.kill(pid, signal.SIGKILL)
        child.wait(timeout=5)
        current = processes()
        hosts = recorded_hosts(hosted_records, run_id, current)
        remaining = {pid: p for pid, p in current.items() if pid != os.getpid()
                     and (p['group'] == child.pid or
                          (pid not in before and pid in hosts) or
                          (pid not in before and owned_path and str(owned_path) in p['command']))}
    result = {'command': command, 'cwd': str(ROOT), 'developer_dir': os.environ.get('DEVELOPER_DIR'),
              'selected_developer_dir': subprocess.check_output(['xcode-select', '-p'], text=True).strip(),
              'duration_seconds': round(time.monotonic() - started, 3), 'exit_code': child.returncode,
              'timeout': timed_out, 'interrupted': interrupted, 'residue_detected': residue,
              'remaining': remaining, 'log': str(evidence / 'build.log')}
    result['success'] = child.returncode == 0 and not (timed_out or interrupted or residue or remaining)
    save(evidence / 'command-result.json', result)
    return result


def xcresult(bundle, kind='summary', test_id=None):
    command = ['xcrun', 'xcresulttool', 'get', 'test-results', kind, '--path', str(bundle)]
    if test_id:
        command.extend(['--test-id', test_id])
    return json.loads(subprocess.check_output(command, text=True, timeout=60))


def check_app(summary):
    return (summary.get('passedTests', 0) > 0 and summary.get('failedTests') == 0
            and summary.get('skippedTests') == 0 and summary.get('result') == 'Passed'
            and not summary.get('testFailures'))


def missing_app_tests(details, selections):
    passed = set()

    def walk(nodes, target=None):
        for node in nodes:
            kind = node['nodeType']
            bundle = node['name'] if kind == 'Unit test bundle' else target
            if kind == 'Test Case':
                if bundle and node.get('result') == 'Passed':
                    passed.add(f"{bundle}/{node['nodeIdentifier']}")
            else:
                walk(node.get('children', []), bundle)

    walk(details['testNodes'])
    return sorted(selection for selection in set(selections)
                  if not any(test == selection or test.startswith(selection + '/') for test in passed))


def normal_koecho_processes():
    proc_pidpath = ctypes.CDLL('/usr/lib/libproc.dylib').proc_pidpath
    proc_pidpath.argtypes = (ctypes.c_int, ctypes.c_void_p, ctypes.c_uint32)
    proc_pidpath.restype = ctypes.c_int
    path_buffer = ctypes.create_string_buffer(4096)
    result = {}
    for pid, process in processes().items():
        if proc_pidpath(pid, path_buffer, len(path_buffer)) <= 0:
            continue
        executable = Path(os.fsdecode(path_buffer.value))
        if executable.parts[-3:] != ('Contents', 'MacOS', 'Koecho'):
            continue
        contents = executable.parent.parent
        if contents.parent.suffix != '.app':
            continue
        try:
            info = plistlib.loads((contents / 'Info.plist').read_bytes())
        except FileNotFoundError:
            continue
        if info.get('CFBundleIdentifier') == 'com.ryotapoi.Koecho':
            result[pid] = {**process, 'executable': str(executable)}
    return result


def history_ui_tests(build_command, evidence, timeout):
    bundle_identifier = 'com.ryotapoi.Koecho.HistoryUITest'
    selection = ['-only-testing:KoechoUITests/HistoryLoadProtectionUITests',
                 '-parallel-testing-enabled', 'NO']
    products = evidence / 'products'
    build_evidence = evidence / 'build'
    build_evidence.mkdir()
    build = run_logged([*build_command, *selection, f'PRODUCT_BUNDLE_IDENTIFIER={bundle_identifier}',
                        f'SYMROOT={products}', 'build-for-testing'], build_evidence, timeout)
    result = {'build': build, 'success': False}
    if not build['success']:
        return result

    try:
        [run] = products.glob('*.xctestrun')
        configuration = plistlib.loads(run.read_bytes())
        [target] = [target for config in configuration['TestConfigurations']
                    for target in config['TestTargets'] if target['BlueprintName'] == 'KoechoUITests']
        app = Path(target['UITargetAppPath'].replace('__TESTROOT__', str(run.parent))).resolve()
        if (not app.is_relative_to(products)
                or target['TestHostBundleIdentifier'] != f'{bundle_identifier}.xctrunner'
                or plistlib.loads((app / 'Contents/Info.plist').read_bytes())['CFBundleIdentifier']
                != bundle_identifier):
            raise RuntimeError('The UI test target does not use the isolated app and runner')
        subprocess.run(['codesign', '--verify', f'-R=identifier "{bundle_identifier}"', str(app)],
                       capture_output=True, text=True, check=True, timeout=30)
        result['app'] = {'path': str(app), 'bundle_identifier': bundle_identifier}

        result['installed_before'] = normal_koecho_processes()
        bundle = evidence / 'tests.xcresult'
        command = ['xcrun', 'xcodebuild', '-xctestrun', str(run), '-destination', 'platform=macOS',
                   *selection, '-resultBundlePath', str(bundle), '-test-timeouts-enabled', 'YES',
                   '-default-test-execution-time-allowance', '60', 'test-without-building']
        environment = dict(os.environ, TEST_RUNNER_KOECHO_HISTORY_UI_TEST_APP_PATH=str(app))
        result['test'] = run_logged(command, evidence, timeout, owned_path=products, environment=environment)
        result['installed_after'] = normal_koecho_processes()
        summary = xcresult(bundle)
        save(evidence / 'test-summary.json', summary)
        save(evidence / 'test-details.json', xcresult(bundle, kind='tests'))
        result['tests'] = summary
        result['success'] = (result['test']['success'] and check_app(summary)
                             and summary.get('totalTestCount') == 2
                             and result['installed_before'] == result['installed_after'])
    except (OSError, ValueError, KeyError, RuntimeError, subprocess.SubprocessError) as error:
        result['result_error'] = str(error)
    return result


def package_summary(path):
    with path.open() as file:
        rows = [json.loads(line) for line in file]
    events = [r['payload'] for r in rows if r['kind'] == 'event']
    definitions = {r['payload']['id']: r['payload'] for r in rows if r['kind'] == 'test'}
    runs = [e for e in events if e['kind'] == 'runEnded']
    total = sum(int(m.group(1)) for e in runs for msg in e.get('messages', [])
                if (m := re.search(r'Test run with (\d+) tests?', msg['text'])))
    failures = [e for e in events if e['kind'] == 'issueRecorded'
                or any(m['symbol'] == 'fail' for m in e.get('messages', []))]
    skipped = [e for e in events if e['kind'] == 'testSkipped']
    targets = sorted({e['testID'].split('.')[0] for e in events if e['kind'] == 'testEnded'
                      and definitions.get(e.get('testID'), {}).get('kind') != 'suite'})
    return {'total': total, 'failed': len(failures), 'skipped': len(skipped), 'failures': failures,
            'targets': targets, 'completed_runs': len(runs),
            'complete': len(runs) == sum(e['kind'] == 'runStarted' for e in events)}


def app_list(path):
    raw = json.loads(path.read_text())
    if raw.get('errors'):
        raise RuntimeError(str(raw['errors']))
    tests = []
    def walk(nodes, target='', suite=''):
        for node in nodes:
            kind, name = node.get('kind'), node.get('name', '')
            if kind == 'test':
                tests.append({'target': target, 'identifier': f'{target}/{suite}/{name}'})
            walk(node.get('children', []), name if kind == 'target' else target,
                 name if kind == 'class' else suite)
    walk(raw.get('values', []))
    return tests


CATALOG = ROOT / 'Koecho/Localizable.xcstrings'


def project_build_command(scheme):
    return ['xcrun', 'xcodebuild', '-project', str(ROOT / 'Koecho.xcodeproj'),
            '-scheme', scheme, '-configuration', 'Debug', '-destination', 'platform=macOS']


def app_stringsdata(build_command, timeout):
    output = subprocess.check_output([*build_command, '-showBuildSettings', '-json'],
                                     cwd=ROOT, text=True, timeout=timeout)
    for entry in json.loads(output):
        if entry['target'] == 'Koecho':
            settings = entry['buildSettings']
            objects = Path(settings['OBJECT_FILE_DIR_normal'])
            architectures = settings['ARCHS'].split()
            break
    else:
        raise RuntimeError('No build settings for the Koecho target')
    sources = {path.stem for path in (ROOT / 'Koecho').rglob('*.swift')}
    # Objects of deleted sources outlive them and would keep their strings from turning stale.
    return sorted(path for architecture in architectures
                  for path in (objects / architecture).glob('*.stringsdata')
                  if path.stem in sources or path.stem.startswith(('Generated', 'Extracted')))


def xcode_json(value, indent=''):
    inner = indent + '  '
    if isinstance(value, dict):
        rows = [inner + json.dumps(k, ensure_ascii=False) + ' : ' + xcode_json(v, inner) for k, v in value.items()]
        return '{\n' + ',\n'.join(rows) + '\n' + indent + '}'
    return json.dumps(value, ensure_ascii=False)


def xcode_catalog_text(catalog):
    order = subprocess.run(['xcrun', 'swift', str(ROOT / 'scripts/xcstrings_key_order.swift')],
                           input=json.dumps(list(catalog['strings'])), check=True, capture_output=True,
                           text=True, timeout=300).stdout
    strings = {key: catalog['strings'][key] for key in json.loads(order)}
    return xcode_json({**catalog, 'strings': strings})


def catalog_problems(before, after):
    strings = after['strings']
    old, new = set(before['strings']), set(strings)
    untranslated = []
    for key, entry in strings.items():
        if not entry.get('shouldTranslate', True):
            continue
        japanese = entry.get('localizations', {}).get('ja', {}).get('stringUnit', {})
        value = japanese.get('value')
        if japanese.get('state') != 'translated' or not isinstance(value, str) or not value.strip():
            untranslated.append(key)
    problems = {
        'added': sorted(new - old),
        'removed': sorted(old - new),
        'changed': sorted(k for k in old & new if before['strings'][k] != strings[k]),
        'stale': sorted(k for k, v in strings.items() if v.get('extractionState') == 'stale'),
        'untranslated': sorted(untranslated),
    }
    return {key: value for key, value in problems.items() if value}


def check_catalog(build_command, timeout):
    """Rewrite the catalog as an Xcode build would, then require it unchanged, translated and free of stale keys.

    Xcode rewrites the file only when its content changes, so formatting alone is not a problem.
    """
    files = app_stringsdata(build_command, timeout)
    if not files:
        raise RuntimeError('No stringsdata for the Koecho target; build first')
    text = CATALOG.read_text()
    with tempfile.TemporaryDirectory() as directory:
        synced = Path(directory) / CATALOG.name
        shutil.copyfile(CATALOG, synced)
        command = ['xcrun', 'xcstringstool', 'sync', str(synced)]
        for path in files:
            command.extend(['--stringsdata', str(path)])
        subprocess.run(command, check=True, capture_output=True, text=True, timeout=120)
        after = json.loads(synced.read_text())
    problems = catalog_problems(json.loads(text), after)
    if json.loads(text) != after:
        CATALOG.write_text(xcode_catalog_text(after))
    result = {'catalog': str(CATALOG.relative_to(ROOT)), 'success': not problems}
    if problems:
        result['problems'] = problems
        result['fix'] = ('Localizable.xcstrings now holds what an Xcode build writes. Delete stale keys and complete '
                         'the Japanese translations flagged as untranslated, including reviewing any older translations. '
                         'Set shouldTranslate to false for keys that do not need translation. Rerun until it passes '
                         'and commit the catalog with the change that altered the strings.')
    return result


HELPER_TEST_DIRECTORIES = ('scripts', '.agents/skills/verify-koecho/scripts')
CHECK_GATES = ('build', 'package-tests', 'app-tests')
FORMAL_INPUTS = 'specs/input-panel'
FORMAL_RECORD = 'verified-inputs.sha256'
FORMAL_TIMEOUT = 2400
PACKAGE_SOURCES = 'Packages/KoechoKit/Sources'
CORE_IMPORTS = {'Foundation', 'CoreFoundation', 'Observation', 'os', 'Synchronization'}
IMPORT = re.compile(r'^\s*((?:@\w+(?:\([^)]*\))?\s+)*)(?:(?:public|package|internal|fileprivate|private)\s+)?'
                    r'import\s+(?:(?:typealias|struct|class|enum|protocol|let|var|func)\s+)?(\w+)')
# unittest on Python 3.9 exits 0 even when discovery finds no tests.
HELPER_TESTS_RAN = re.compile(r'^Ran [1-9]\d* tests?\b', re.M)


def module_boundary_problems(root):
    problems = []
    for path in sorted((root / PACKAGE_SOURCES).rglob('*.swift')):
        module = path.relative_to(root / PACKAGE_SOURCES).parts[0]
        for number, line in enumerate(path.read_text().splitlines(), 1):
            location = f'{path.relative_to(root)}:{number}'
            for statement in line.split(';'):
                match = IMPORT.match(statement)
                if not match:
                    continue
                if '@_exported' in match.group(1):
                    problems.append({'location': location, 'fix': 'Do not re-export modules; import them where used.'})
                elif module == 'KoechoCore' and match.group(2) not in CORE_IMPORTS:
                    problems.append({'location': location,
                                     'fix': f'KoechoCore must not import {match.group(2)}. Move OS-facing code to '
                                            'KoechoPlatform and keep Core on ' + ', '.join(sorted(CORE_IMPORTS)) + '.'})
    return problems


def debug_id(project_path):
    started = time.monotonic()
    command = ['/usr/bin/plutil', '-convert', 'xml1', '-o', '-', str(project_path)]
    result = {'success': False, 'project': str(project_path)}
    try:
        converted = subprocess.run(command, capture_output=True, check=True, timeout=30)
        project = plistlib.loads(converted.stdout)
        objects = project['objects']
        targets = (objects[target] for target in objects[project['rootObject']]['targets'])
        app, = (target for target in targets if target['name'] == 'Koecho'
                and target.get('productType') == 'com.apple.product-type.application')
        configurations = [objects[configuration]
                          for configuration in objects[app['buildConfigurationList']]['buildConfigurations']]
        identifiers = {}
        for name in ('Debug', 'Release'):
            configuration, = (item for item in configurations if item['name'] == name)
            identifier = configuration['buildSettings']['PRODUCT_BUNDLE_IDENTIFIER']
            if not re.fullmatch(r'[A-Za-z0-9.-]+', identifier):
                raise ValueError(f'{name} PRODUCT_BUNDLE_IDENTIFIER must be a literal bundle ID: {identifier!r}')
            identifiers[name] = identifier
        result['bundle_identifiers'] = identifiers
        if identifiers['Debug'] == identifiers['Release']:
            result['message'] = f'Debug and Release use the same bundle ID: {identifiers["Debug"]}'
        else:
            result['success'] = True
    except subprocess.CalledProcessError as error:
        diagnostic = (error.stderr or error.stdout).decode(errors='replace').strip()
        result['message'] = f'Could not read the Xcode project: {diagnostic or error}'
    except (OSError, subprocess.TimeoutExpired, plistlib.InvalidFileException, KeyError, TypeError, ValueError) as error:
        result['message'] = f'Could not compare the Koecho Debug and Release bundle IDs: {error}'
    result['duration_seconds'] = round(time.monotonic() - started, 3)
    return result


def formal_inputs():
    directory = ROOT / FORMAL_INPUTS
    tracked = subprocess.check_output(['git', 'ls-files', '-z', '--', '.'], cwd=directory)
    names = set(tracked.split(b'\0')) - {b'', os.fsencode(FORMAL_RECORD)}
    return {name: (directory / os.fsdecode(name)).read_bytes() for name in sorted(names)}


def formal_digest(inputs):
    digest = hashlib.sha256()
    for name, content in inputs.items():
        digest.update(name + b'\0')
        digest.update(hashlib.sha256(content).digest())
    return digest.hexdigest()


def formal(evidence, timeout, *, force=False):
    started = time.monotonic()
    result = {'success': False}
    record = ROOT / FORMAL_INPUTS / FORMAL_RECORD
    try:
        inputs = formal_inputs()
        digest = formal_digest(inputs)
        result['inputs_sha256'] = digest
        recorded = None
        with suppress(FileNotFoundError):
            recorded = record.read_bytes().strip()
        if not force and recorded == digest.encode('ascii'):
            result.update(success=True, message='通した入力と同じ')
        elif not force and not subprocess.check_output(
                ['git', 'status', '--porcelain', '--', FORMAL_INPUTS], cwd=ROOT):
            result['message'] = '通した記録が無い。scripts/verify.py formal --run <run> で全件を検査してください。'
        else:
            with tempfile.TemporaryDirectory(prefix='koecho-formal-inputs-') as directory:
                snapshot = Path(directory)
                for name, content in inputs.items():
                    path = snapshot / os.fsdecode(name)
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(content)
                result['verification'] = run_logged(
                    [sys.executable, '-B', str(snapshot / 'verify.py')], evidence, timeout)
            if not result['verification']['success']:
                result['message'] = '形式検査が失敗したため記録を更新しませんでした。'
            elif formal_inputs() != inputs:
                result['message'] = '検査中に入力が変わりました。入力を確定してから再実行してください。'
            else:
                with tempfile.TemporaryDirectory(dir=record.parent) as directory:
                    updated = Path(directory) / record.name
                    updated.write_text(digest + '\n', encoding='ascii')
                    updated.replace(record)
                result.update(success=True, message='全件を検査し、記録を更新しました。')
    except (OSError, subprocess.SubprocessError) as error:
        result['message'] = str(error)
    result['duration_seconds'] = round(time.monotonic() - started, 3)
    return result


def compile_swift_runner(evidence, timeout):
    try:
        swiftc = Path(subprocess.check_output(
            ['xcrun', '--find', 'swiftc'], text=True, timeout=timeout).strip())
        modules = swiftc.parent.parent / 'lib/swift/host'
        sources = sorted((ROOT / 'scripts/source_rules').glob('*.swift'))
        binary = evidence / 'source-rules'
        compile_evidence = evidence / 'compile'
        compile_evidence.mkdir()
        return run_logged(
            [str(swiftc), '-I', str(modules), '-L', str(modules),
             '-Xlinker', '-rpath', '-Xlinker', str(modules),
             '-lSwiftSyntax', '-lSwiftParser', *map(str, sources), '-o', str(binary)],
            compile_evidence, timeout)
    except (OSError, subprocess.SubprocessError) as error:
        return {'success': False, 'message': str(error)}


def source_rules(evidence, timeout):
    started = time.monotonic()
    result = {'success': False}
    try:
        python_evidence = evidence / 'python'
        python_evidence.mkdir()
        result['python'] = run_logged(
            [sys.executable, '-B', str(ROOT / 'scripts/source_rules/check_python.py'), str(ROOT)],
            python_evidence, timeout)
        result['compile'] = compile_swift_runner(evidence, timeout)
        if result['compile']['success']:
            run_evidence = evidence / 'run'
            run_evidence.mkdir()
            result['run'] = run_logged(
                [str(evidence / 'source-rules'), str(ROOT), PYTHON_SOURCE_RULE], run_evidence, timeout)
            result['success'] = result['python']['success'] and result['run']['success']
    except (OSError, subprocess.SubprocessError) as error:
        result['message'] = str(error)
    result['duration_seconds'] = round(time.monotonic() - started, 3)
    return result


def check_comment_budget(evidence, compilation, timeout, *, update=False):
    if not compilation or not compilation['success']:
        return {'success': False, 'message': 'The SwiftSyntax runner is unavailable.'}
    return comment_budget(ROOT, evidence / 'source-rules', timeout, update=update)


def check(run, timeout):
    """Run every automatic gate so a change never depends on choosing the right subset."""
    evidence = ROOT / '.tmp/verification/cli' / run
    evidence.mkdir(parents=True, exist_ok=False)
    steps = []
    for directory in HELPER_TEST_DIRECTORIES:
        command = [sys.executable, '-B', '-m', 'unittest', 'discover', '-s', directory, '-p', 'test_*.py']
        log = evidence / ('helper-' + directory.replace('/', '_') + '.log')
        with log.open('w') as output:
            completed = subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT,
                                       timeout=timeout)
        ran = bool(HELPER_TESTS_RAN.search(log.read_text()))
        steps.append({'step': 'helper-tests', 'directory': directory, 'exit_code': completed.returncode,
                      'log': str(log), 'tests_ran': ran, 'success': completed.returncode == 0 and ran})
    boundaries = module_boundary_problems(ROOT)
    steps.append({'step': 'module-boundaries', 'problems': boundaries, 'success': not boundaries})
    steps.append({'step': 'debug-id', **debug_id(ROOT / 'Koecho.xcodeproj/project.pbxproj')})
    surfaces_evidence = evidence / 'surfaces'
    surfaces_evidence.mkdir()
    steps.append({'step': 'surfaces', **check_surfaces(ROOT, surfaces_evidence, timeout)})
    steps.append({'step': 'docs-links', **check_docs_links(ROOT, timeout)})
    steps.append({'step': 'adr-references', **check_adr_references(ROOT)})
    formal_evidence = evidence / 'formal'
    formal_evidence.mkdir()
    steps.append({'step': 'formal', **formal(formal_evidence, FORMAL_TIMEOUT)})
    source_rules_evidence = evidence / 'source-rules'
    source_rules_evidence.mkdir()
    rules = source_rules(source_rules_evidence, timeout)
    steps.append({'step': 'source-rules', **rules})
    steps.append({'step': 'comment-budget',
                  **check_comment_budget(source_rules_evidence, rules.get('compile'), timeout)})
    for gate in CHECK_GATES:
        gate_run = f'{run}-{gate}'
        completed = subprocess.run([sys.executable, '-B', str(Path(__file__).resolve()), gate,
                                    '--run', gate_run, '--timeout', str(timeout)],
                                   cwd=ROOT, capture_output=True, text=True)
        steps.append({'step': gate, 'exit_code': completed.returncode,
                      'result': str(ROOT / '.tmp/verification/cli' / gate_run / 'result.json'),
                      'success': completed.returncode == 0})
    result = {'success': all(step['success'] for step in steps),
              'failed_steps': [step['step'] for step in steps if not step['success']], 'steps': steps}
    save(evidence / 'result.json', result)
    return result


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=[*XCODE_ACTIONS, 'formal', 'results', 'log', 'cleanup-hosted-defaults'])
    parser.add_argument('--record', type=Path, action='append', default=[])
    parser.add_argument('--run')
    parser.add_argument('--only', action='append', default=[])
    parser.add_argument('--filter')
    parser.add_argument('--timeout', type=float)
    parser.add_argument('--path', type=Path)
    parser.add_argument('--test-id')
    parser.add_argument('--pattern', default=r'error:|warning:|failed|failure|timed out')
    parser.add_argument('--limit', type=int, default=30)
    parser.add_argument('--update', action='store_true')
    ns = parser.parse_args()
    if ns.update and ns.action != 'comment-budget':
        parser.error('--update is for comment-budget')
    if ns.action in XCODE_ACTIONS:
        require_xcode_version()
    if ns.timeout is None:
        ns.timeout = FORMAL_TIMEOUT if ns.action == 'formal' else 600
    if ns.action == 'cleanup-hosted-defaults':
        if not ns.record:
            parser.error('--record must explicitly name each launch ownership JSON')
        result = cleanup_hosted_defaults(ns.record)
        print(json.dumps(result, indent=2))
        raise SystemExit(0 if result['success'] else 1)
    if ns.action == 'results':
        print(json.dumps(xcresult(ns.path, 'test-details' if ns.test_id else 'summary', ns.test_id), indent=2))
        return
    if ns.action == 'strings':
        if ns.timeout <= 0:
            parser.error('--timeout must be positive')
        result = check_catalog([*project_build_command('Koecho'), 'build'], ns.timeout)
        print(json.dumps(result, indent=2))
        raise SystemExit(0 if result['success'] else 1)
    if ns.action == 'log':
        matches = [(n, line.rstrip()) for n, line in enumerate(ns.path.open(), 1)
                   if re.search(ns.pattern, line, re.IGNORECASE)]
        print(json.dumps({'total': len(matches), 'truncated': len(matches) > ns.limit,
                          'matches': matches[:ns.limit], 'full_log': str(ns.path)}, indent=2))
        return
    if ns.action == 'comment-budget' and ns.run is None:
        ns.run = 'comment-budget-' + uuid.uuid4().hex
    if not ns.run or Path(ns.run).name != ns.run or ns.run in ('.', '..'):
        parser.error('--run must be a new single directory name')
    if ns.timeout <= 0:
        parser.error('--timeout must be positive')
    if ns.only and ns.action not in ('app-tests', 'app-list'):
        parser.error('--only is for App tests')
    if ns.filter and ns.action != 'package-tests':
        parser.error('--filter is for Package tests')
    if any(not t.startswith('KoechoTests/') for t in ns.only):
        parser.error('--only must be a discovered KoechoTests/<suite>/<test> identifier')
    if ns.action == 'check':
        result = check(ns.run, ns.timeout)
        print(json.dumps(result, indent=2))
        raise SystemExit(0 if result['success'] else 1)
    evidence = ROOT / '.tmp/verification/cli' / ns.run
    evidence.mkdir(parents=True, exist_ok=False)
    if ns.action == 'comment-budget':
        compilation = compile_swift_runner(evidence, ns.timeout)
        result = check_comment_budget(evidence, compilation, ns.timeout, update=ns.update)
        result['compile'] = compilation
        save(evidence / 'result.json', result)
        print(json.dumps(result, indent=2))
        raise SystemExit(0 if result['success'] else 1)
    if ns.action == 'formal':
        result = formal(evidence, ns.timeout, force=True)
        save(evidence / 'result.json', result)
        print(json.dumps(result, indent=2))
        raise SystemExit(0 if result['success'] else 1)
    if ns.action.startswith('package'):
        command = ['xcrun', 'swift', 'test', '--package-path', str(ROOT / 'Packages/KoechoKit')]
        if ns.action == 'package-list':
            command.append('list')
        else:
            # --xunit-output alone does not report Swift Testing results.
            command.extend(['--event-stream-output-path', str(evidence / 'events.jsonl')])
            if ns.filter:
                command.extend(['--filter', ns.filter])
    else:
        scheme = 'Koecho History UI' if ns.action == 'history-ui-tests' else 'Koecho'
        command = project_build_command(scheme)
        if ns.action == 'history-ui-tests':
            result = history_ui_tests(command, evidence, ns.timeout)
            save(evidence / 'result.json', result)
            print(json.dumps(result, indent=2))
            raise SystemExit(0 if result['success'] else 1)
        elif ns.action == 'build':
            command.append('build')
        else:
            command.extend(['-only-testing:' + t for t in ns.only or ['KoechoTests']])
            command.extend(['-skip-testing:KoechoUITests', '-parallel-testing-enabled', 'NO'])
            if ns.action == 'app-list':
                command.extend(['test', '-enumerate-tests', '-test-enumeration-format', 'json',
                                '-test-enumeration-output-path', str(evidence / 'tests.json')])
            else:
                command.extend(['-resultBundlePath', str(evidence / 'tests.xcresult'),
                                '-test-timeouts-enabled', 'YES',
                                '-default-test-execution-time-allowance', '60', 'test'])
    environment = None
    ownership = None
    if ns.action == 'app-tests':
        ownership = evidence / 'hosted-defaults'
        ownership.mkdir()
        environment = dict(os.environ)
        # xcodebuild forwards TEST_RUNNER_ variables to the actual test host without the prefix.
        environment['TEST_RUNNER_KOECHO_HOSTED_DEFAULTS_DIRECTORY'] = str(ownership)
        environment['TEST_RUNNER_KOECHO_HOSTED_DEFAULTS_RUN'] = ns.run
    result = run_logged(command, evidence, ns.timeout, environment=environment,
                        hosted_records=ownership, run_id=ns.run)
    result['build_cache'] = 'package_default' if ns.action.startswith('package') else 'xcode_default'
    if ns.action == 'app-tests':
        cleanup = cleanup_hosted_defaults(sorted(ownership.glob('*.json')), ns.run)
        save(evidence / 'hosted-defaults-cleanup.json', cleanup)
        result['hosted_defaults'] = cleanup
        result['success'] = result['success'] and cleanup['success']
    try:
        if ns.action == 'build' and result['success']:
            result['strings'] = check_catalog(command, ns.timeout)
            result['success'] = result['strings']['success']
        elif ns.action == 'app-list':
            tests = app_list(evidence / 'tests.json')
            save(evidence / 'test-list.json', tests)
            result['discovery'] = {'total': len(tests), 'targets': sorted({t['target'] for t in tests}),
                                   'full_list': str(evidence / 'test-list.json')}
            result['success'] = result['success'] and bool(tests) and result['discovery']['targets'] == ['KoechoTests']
        elif ns.action == 'package-list':
            tests = [line for line in (evidence / 'build.log').read_text().splitlines()
                     if re.match(r'^Koecho(Core|Platform)Tests\.', line)]
            save(evidence / 'test-list.json', tests)
            result['discovery'] = {'total': len(tests), 'targets': sorted({t.split('.')[0] for t in tests}),
                                   'full_list': str(evidence / 'test-list.json')}
            result['success'] = result['success'] and bool(tests) and result['discovery']['targets'] == ['KoechoCoreTests', 'KoechoPlatformTests']
        elif ns.action == 'app-tests' and (evidence / 'tests.xcresult').exists():
            summary = xcresult(evidence / 'tests.xcresult')
            save(evidence / 'test-summary.json', summary)
            result['tests'] = summary
            result['success'] = result['success'] and check_app(summary)
            if ns.only and result['success']:
                details = xcresult(evidence / 'tests.xcresult', kind='tests')
                save(evidence / 'test-details.json', details)
                missing = missing_app_tests(details, ns.only)
                if missing:
                    result['missing_tests'] = missing
                    result['success'] = False
        elif ns.action == 'package-tests' and (evidence / 'events.jsonl').exists():
            summary = package_summary(evidence / 'events.jsonl')
            save(evidence / 'test-summary.json', summary)
            result['tests'] = summary
            result['success'] = (result['success'] and summary['total'] > 0 and summary['complete']
                                 and not (summary['failed'] or summary['skipped']))
            if not ns.filter:
                result['success'] = result['success'] and summary['targets'] == ['KoechoCoreTests', 'KoechoPlatformTests']
        elif ns.action.endswith('tests'):
            result['success'] = False
            result['result_error'] = 'No test result artifact'
    except Exception as error:
        result['success'] = False
        result['result_error'] = str(error)
    save(evidence / 'result.json', result)
    print(json.dumps(result, indent=2))
    raise SystemExit(0 if result['success'] else 1)


if __name__ == '__main__':
    main()
