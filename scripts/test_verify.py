"""Regression checks for false passes, truncation and owned timeout cleanup."""
from contextlib import nullcontext
import io
import json
import os
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
import subprocess
import uuid

import verify


def invoke_without_xcode_check():
    with patch.object(verify, 'require_xcode_version'):
        verify.main()


class XcodeVersionTests(unittest.TestCase):
    def test_targeted_actions_reject_missing_and_mismatched_versions_before_work(self):
        for action in ('check', 'build', 'strings', 'app-tests', 'app-list', 'history-ui-tests',
                       'package-tests', 'package-list'):
            for version in (None, '27.2'):
                with self.subTest(action=action, version=version), tempfile.TemporaryDirectory() as directory:
                    root = Path(directory)
                    if version is not None:
                        (root / '.xcode-version').write_text(version + '\n')
                    stdout = io.StringIO()
                    with patch.object(verify, 'ROOT', root), patch.object(sys, 'stdout', stdout), \
                         patch.object(sys, 'argv', ['verify.py', action, '--run', 'blocked']), \
                         patch.object(verify.subprocess, 'check_output', return_value='Xcode 27.3\n') as probe, \
                         patch.object(verify.subprocess, 'run') as other_command:
                        with self.assertRaises(SystemExit) as exit_result:
                            verify.main()
                    self.assertEqual(stdout.getvalue(), '')
                    self.assertFalse((root / '.tmp').exists())
                    other_command.assert_not_called()
                    self.assertIn('.xcode-version', str(exit_result.exception))
                    if version is None:
                        probe.assert_not_called()
                    else:
                        self.assertEqual(probe.call_args.args[0], ['xcodebuild', '-version'])
                        self.assertIn('Xcode 27.2', str(exit_result.exception))
                        self.assertIn('DEVELOPER_DIR=/Applications/', str(exit_result.exception))

    def test_matching_first_line_allows_work_with_any_build_number(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / '.xcode-version').write_text('27.3\n')
            with patch.object(verify, 'ROOT', root), patch.object(sys, 'stdout', io.StringIO()), \
                 patch.object(sys, 'argv', ['verify.py', 'strings']), \
                 patch.object(verify.subprocess, 'check_output', return_value='Xcode 27.3\nBuild version other\n'), \
                 patch.object(verify, 'check_catalog', return_value={'success': True}):
                with self.assertRaises(SystemExit) as exit_result:
                    verify.main()
            self.assertEqual(exit_result.exception.code, 0)

    def test_nonmatching_first_line_or_failed_version_command_stops_verification(self):
        for output in ('Xcode 27.3 \n', 'Xcode 27.3.0\n', '\nXcode 27.3\n',
                       subprocess.CalledProcessError(1, ['xcodebuild', '-version'], output='Xcode 27.3\n')):
            with self.subTest(output=output), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root / '.xcode-version').write_text('27.3\n')
                with patch.object(verify, 'ROOT', root), \
                     patch.object(sys, 'argv', ['verify.py', 'check', '--run', 'blocked']), \
                     patch.object(verify.subprocess, 'check_output', side_effect=[output]), \
                     self.assertRaises(SystemExit):
                    verify.main()
                self.assertFalse((root / '.tmp').exists())

    def test_non_xcode_actions_can_run_without_version_file(self):
        for action, arguments, operation in (
            ('formal', ['--run', 'formal'], 'formal'),
            ('results', ['--path', 'unused'], 'xcresult'),
            ('cleanup-hosted-defaults', ['--record', 'unused'], 'cleanup_hosted_defaults'),
            ('log', ['--path', 'log.txt'], None),
        ):
            with self.subTest(action=action), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root / 'log.txt').write_text('error: fixture\n')
                if action == 'log':
                    arguments = ['--path', str(root / 'log.txt')]
                stdout = io.StringIO()
                handler = patch.object(verify, operation, return_value={'success': True}) if operation else nullcontext()
                with patch.object(verify, 'ROOT', root), patch.object(sys, 'stdout', stdout), \
                     patch.object(sys, 'argv', ['verify.py', action, *arguments]), \
                     patch.object(verify.subprocess, 'check_output') as probe, handler:
                    if action in ('formal', 'cleanup-hosted-defaults'):
                        with self.assertRaises(SystemExit) as exit_result:
                            verify.main()
                        self.assertEqual(exit_result.exception.code, 0)
                    else:
                        verify.main()
                probe.assert_not_called()
                self.assertTrue(json.loads(stdout.getvalue()))


class VerificationTests(unittest.TestCase):
    def test_disappearing_residue_does_not_interrupt_cleanup_or_result_saving(self):
        for disappearing_signal, wait_error in (
            (verify.signal.SIGTERM, subprocess.TimeoutExpired('fake-command', 1)),
            (verify.signal.SIGKILL, KeyboardInterrupt()),
        ):
            with self.subTest(signal=disappearing_signal), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                evidence = root / '.tmp/verification/cli/race'
                child = Mock(pid=1000, returncode=0)
                child.wait.side_effect = [wait_error, 0]
                running = {}
                clock = Mock(return_value=0)

                def launch_command(*args, **kwargs):
                    running.update({
                        12345: {'group': child.pid, 'started': 'first start', 'command': 'first'},
                        23456: {'group': child.pid, 'started': 'second start', 'command': 'second'},
                    })
                    return child

                def terminate(pid, sig):
                    if pid == 12345 and sig == disappearing_signal:
                        running.pop(pid)
                        raise ProcessLookupError(pid)
                    if sig == verify.signal.SIGKILL:
                        running.pop(pid)

                def finish_grace_period(_):
                    clock.return_value = 6

                with patch.object(verify, 'ROOT', root), \
                     patch.object(sys, 'argv', ['verify.py', 'build', '--run', 'race']), \
                     patch.object(sys, 'stdout', io.StringIO()), \
                     patch.object(verify, 'processes', side_effect=lambda: dict(running)), \
                     patch.object(verify.subprocess, 'Popen', side_effect=launch_command), \
                     patch.object(verify.subprocess, 'check_output', return_value='/Xcode/Developer'), \
                     patch.object(verify.time, 'monotonic', clock), \
                     patch.object(verify.time, 'sleep', side_effect=finish_grace_period), \
                     patch.object(verify.os, 'kill', side_effect=terminate):
                    with self.assertRaises(SystemExit) as exit_result:
                        invoke_without_xcode_check()
                self.assertEqual(exit_result.exception.code, 1)
                self.assertFalse(running)
                for name in ('command-result.json', 'result.json'):
                    result = json.loads((evidence / name).read_text())
                    self.assertEqual(result['timeout'], disappearing_signal == verify.signal.SIGTERM)
                    self.assertEqual(result['interrupted'], disappearing_signal == verify.signal.SIGKILL)
                    self.assertEqual(set(result['residue_detected']), {'12345', '23456'})
                    self.assertFalse(result['remaining'])
                    self.assertFalse(result['success'])

    def test_detached_residue_cleanup_leaves_other_hosts_in_shared_cache_running(self):
        with tempfile.TemporaryDirectory() as directory:
            evidence = Path(directory)
            records = evidence / 'hosted-defaults'
            records.mkdir()
            launch = str(uuid.uuid4()).upper()
            process = {'group': 9, 'started': 'owned start', 'command': '/shared/Koecho'}
            (records / (launch + '.json')).write_text(json.dumps({
                'version': 1, 'launchID': launch,
                'suiteName': 'com.ryotapoi.Koecho.hosted-tests-' + launch,
                'pid': 12345, 'started': process['started'], 'command': process['command'],
                'runID': 'owned-run'}))
            running = {}
            child = Mock(pid=1000, returncode=0)

            def launch_command(*args, **kwargs):
                running.update({12345: process, 54321: dict(process)})
                return child

            def terminate(pid, sig):
                running.pop(pid)

            with patch.object(verify, 'processes', side_effect=lambda: dict(running)), \
                 patch.object(verify.subprocess, 'Popen', side_effect=launch_command), \
                 patch.object(verify.subprocess, 'check_output', return_value='/Xcode/Developer'), \
                 patch.object(verify.os, 'kill', side_effect=terminate) as kill:
                result = verify.run_logged(['fake-command'], evidence,
                                           hosted_records=records, run_id='owned-run')
            kill.assert_called_once_with(12345, verify.signal.SIGTERM)
            self.assertEqual(set(running), {54321})
            self.assertEqual(set(result['residue_detected']), {12345})
            self.assertFalse(result['remaining'])
            self.assertFalse(result['success'])

    def test_processes_separates_start_time_and_command_across_parent_locales(self):
        command = '/引  cache/Koecho.app/Contents/MacOS/Koecho --fixture 引\tb  c'

        def ps_output(_args, *, encoding=None, env=None, **_options):
            child_environment = os.environ if env is None else env
            child_locale = child_environment['LC_ALL']
            started = ('日 12/13 04:27:33 2026' if child_locale == 'ja_JP.UTF-8'
                       else 'Sun Dec 13 04:27:33 2026')
            displayed_command = command.replace('引', 'M-eM-<M^U') if child_locale == 'C' else command
            output = f'12345 9 {started}    {displayed_command}\n'.encode('utf-8')
            parent_encoding = 'ascii' if os.environ['LC_ALL'] == 'C' else 'utf-8'
            return output.decode(encoding or parent_encoding)

        for locale in ('ja_JP.UTF-8', 'en_US.UTF-8', 'C'):
            with self.subTest(locale=locale), patch.dict(os.environ, LC_ALL=locale), \
                 patch.object(verify.subprocess, 'check_output', side_effect=ps_output):
                self.assertEqual(verify.processes(), {
                    12345: {'group': 9, 'started': 'Sun Dec 13 04:27:33 2026', 'command': command},
                })
                self.assertEqual(os.environ['LC_ALL'], locale)

    def test_detached_host_ownership_uses_launch_identity_not_shared_build_path(self):
        with tempfile.TemporaryDirectory() as directory:
            directory = Path(directory)
            launch = str(uuid.uuid4()).upper()
            path = directory / (launch + '.json')
            process = {'group': 9, 'started': 'Wed Dec 9 04:50:18 2026',
                       'command': '/shared  cache/Koecho.app/Contents/MacOS/Koecho --fixture a\tb  c'}
            record = {'version': 1, 'launchID': launch,
                      'suiteName': 'com.ryotapoi.Koecho.hosted-tests-' + launch,
                      'pid': 12345, 'started': process['started'], 'command': process['command'],
                      'runID': 'owned-run'}
            path.write_text(json.dumps(record))
            rows = ''.join(f"{pid} 9 Wed Dec  9 04:50:18 2026     {process['command']}\n"
                           for pid in (12345, 54321))
            with patch.object(verify.subprocess, 'check_output', return_value=rows):
                current = verify.processes()
            self.assertEqual(verify.recorded_hosts(directory, 'owned-run', current), {12345: process})
            self.assertEqual(verify.recorded_hosts(directory, 'another-run', current), {})
            self.assertEqual(verify.recorded_hosts(directory, 'owned-run', {
                12345: {**process, 'started': 'reused PID'}}), {})
            path.write_text('{unfinished')
            self.assertEqual(verify.recorded_hosts(directory, 'owned-run', current), {})

    def test_owned_defaults_cleanup_checks_ownership_liveness_and_recovery(self):
        with tempfile.TemporaryDirectory() as directory:
            launch = str(uuid.uuid4()).upper()
            path = Path(directory) / (launch + '.json')
            record = {'version': 1, 'launchID': launch,
                      'suiteName': 'com.ryotapoi.Koecho.hosted-tests-' + launch,
                      'pid': 12345, 'started': 'start', 'command': '/run/scratch/Koecho',
                      'runID': 'owned-run', 'appCleanup': False}
            path.write_text(json.dumps(record))
            present = subprocess.CompletedProcess([], 0, stdout='sentinel = value', stderr='')
            absent = subprocess.CompletedProcess([], 1, stdout='', stderr='Domain does not exist')
            deleted = subprocess.CompletedProcess([], 0, stdout='', stderr='')
            with patch.object(verify, 'processes', return_value={}), patch.object(
                    verify.subprocess, 'run', side_effect=[present, deleted, absent, absent]) as execute:
                result = verify.cleanup_hosted_defaults([path], 'owned-run', Path('/run/scratch'))
                self.assertTrue(result['success'])
                self.assertTrue(result['domains'][0]['recovered_by_helper'])
                self.assertEqual(execute.call_args_list[1].args[0],
                                 ['/usr/bin/defaults', 'delete', record['suiteName']])
            with patch.object(verify, 'processes', return_value={}), patch.object(
                    verify.subprocess, 'run', side_effect=[absent, absent, absent]) as execute:
                self.assertTrue(verify.cleanup_hosted_defaults([path])['success'])
                self.assertTrue(all(call.args[0][1] == 'read' for call in execute.call_args_list))
            empty = subprocess.CompletedProcess([], 0, stdout='{\n}', stderr='')
            not_found = subprocess.CompletedProcess([], 1, stdout='',
                stderr=f"Error: Domain '{record['suiteName']}' not found.")
            with patch.object(verify, 'processes', return_value={}), patch.object(
                    verify.subprocess, 'run', side_effect=[empty, not_found, not_found]) as execute:
                self.assertTrue(verify.cleanup_hosted_defaults([path])['success'])
                self.assertTrue(all(call.args[0][1] == 'read' for call in execute.call_args_list))
            with patch.object(verify, 'processes', return_value={12345: {}}), patch.object(
                    verify.subprocess, 'run') as execute:
                self.assertFalse(verify.cleanup_hosted_defaults([path])['success'])
                execute.assert_not_called()
            for changes in ({'suiteName': 'normal-domain'}, {'runID': 'another-run'},
                            {'launchID': str(uuid.uuid4()).upper()}):
                path.write_text(json.dumps({**record, **changes}))
                with patch.object(verify.subprocess, 'run') as execute:
                    self.assertFalse(verify.cleanup_hosted_defaults([path], 'owned-run')['success'])
                    execute.assert_not_called()
            path.write_text(json.dumps(record))
            with patch.object(verify, 'processes', return_value={}), patch.object(
                    verify.subprocess, 'run', side_effect=[present,
                        subprocess.CompletedProcess([], 1, stdout='', stderr='write failed')]):
                self.assertFalse(verify.cleanup_hosted_defaults([path])['success'])
                self.assertEqual(json.loads(path.read_text()), record)
            self.assertFalse(verify.cleanup_hosted_defaults([])['success'])

    def test_app_zero_failures_skips_and_missing_result_do_not_pass(self):
        valid = {'passedTests': 2, 'failedTests': 0, 'skippedTests': 0, 'result': 'Passed'}
        self.assertTrue(verify.check_app(valid))
        for changes in ({'passedTests': 0}, {'failedTests': 1}, {'skippedTests': 1},
                        {'result': 'Failed'}, {'testFailures': [{'message': 'failure'}]}):
            self.assertFalse(verify.check_app({**valid, **changes}))
        self.assertFalse(verify.check_app({}))

    def test_selected_app_tests_require_passed_cases_matching_each_selection(self):
        plain = 'SettingsTests/startup()'
        parameterized = 'InputTests/edit(text:)'
        details = {'testNodes': [{'nodeType': 'Test Plan', 'children': [
            {'nodeType': 'Unit test bundle', 'name': 'KoechoTests', 'children': [
                {'nodeType': 'Test Suite', 'children': [
                    {'nodeType': 'Test Case', 'nodeIdentifier': plain, 'result': 'Passed'}]},
                {'nodeType': 'Test Suite', 'children': [
                    {'nodeType': 'Test Case', 'nodeIdentifier': parameterized, 'result': 'Passed',
                     'children': [{'nodeType': 'Arguments', 'result': 'Passed'}]}]},
            ]},
        ]}]}
        summary = {'passedTests': 2, 'failedTests': 0, 'skippedTests': 0, 'result': 'Passed'}
        for only, totals, recovered, expected_exit, missing in (
            ([plain, parameterized], summary, True, 0, []),
            (['SettingsTests', parameterized], summary, True, 0, []),
            ([plain, parameterized, 'InputTests/missing()'], summary, True, 1, ['KoechoTests/InputTests/missing()']),
            ([plain, parameterized, 'Input'], summary, True, 1, ['KoechoTests/Input']),
            ([plain, parameterized], {**summary, 'failedTests': 1}, True, 1, []),
            ([plain, parameterized], summary, False, 1, []),
        ):
            with self.subTest(only=only, totals=totals, recovered=recovered), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                evidence = root / '.tmp/verification/cli/selected'
                argv = ['verify.py', 'app-tests', '--run', 'selected']
                for selection in only:
                    argv.extend(['--only', f'KoechoTests/{selection}'])

                def run(*args, **kwargs):
                    (evidence / 'tests.xcresult').mkdir()
                    return {'success': True}

                with patch.object(verify, 'ROOT', root), patch.object(sys, 'argv', argv), \
                     patch.object(sys, 'stdout', io.StringIO()), \
                     patch.object(verify, 'run_logged', side_effect=run), \
                     patch.object(verify, 'cleanup_hosted_defaults', return_value={'success': recovered}), \
                     patch.object(verify, 'xcresult', side_effect=[totals, details]):
                    with self.assertRaises(SystemExit) as result:
                        invoke_without_xcode_check()
                self.assertEqual(result.exception.code, expected_exit)
                report = json.loads((evidence / 'result.json').read_text())
                self.assertEqual(report['success'], expected_exit == 0)
                self.assertEqual(report['tests'], totals)
                self.assertEqual(report['hosted_defaults']['success'], recovered)
                self.assertEqual(report.get('missing_tests', []), missing)

    def test_history_ui_tests_refuse_to_launch_an_app_with_the_regular_identifier(self):
        with tempfile.TemporaryDirectory() as directory:
            evidence = Path(directory)
            products = evidence / 'products'
            contents = products / 'Debug/Koecho.app/Contents'
            contents.mkdir(parents=True)
            (contents / 'Info.plist').write_bytes(plistlib.dumps({
                'CFBundleIdentifier': 'com.ryotapoi.Koecho',
            }))
            (products / 'suite.xctestrun').write_bytes(plistlib.dumps({
                'TestConfigurations': [{'TestTargets': [{
                    'BlueprintName': 'KoechoUITests',
                    'UITargetAppPath': '__TESTROOT__/Debug/Koecho.app',
                    'TestHostBundleIdentifier': 'com.ryotapoi.Koecho.HistoryUITest.xctrunner',
                }]}],
            }))
            with patch.object(verify, 'run_logged', return_value={'success': True}) as run:
                result = verify.history_ui_tests(['xcrun', 'xcodebuild'], evidence, 10)
            self.assertFalse(result['success'])
            self.assertEqual(run.call_count, 1)
            self.assertEqual(run.call_args.args[0][-1], 'build-for-testing')

    def test_history_ui_tests_report_normal_app_changes_across_test_run(self):
        for launch in ('installed', 'installed with arguments', 'Xcode'):
            for change in ('none', 'disappeared', 'appeared', 'new PID', 'new start'):
                with self.subTest(launch=launch, change=change), tempfile.TemporaryDirectory() as directory:
                    evidence = Path(directory).resolve()
                    products = evidence / 'products'
                    test_app = products / 'Debug/Koecho.app'
                    normal_app = (evidence / 'Custom Build Products/Debug/Koecho.app'
                                  if launch == 'Xcode' else Path('/Applications/Koecho.app'))
                    regular_id = 'com.ryotapoi.Koecho'
                    test_id = regular_id + '.HistoryUITest'
                    (test_app / 'Contents').mkdir(parents=True)
                    (test_app / 'Contents/Info.plist').write_bytes(plistlib.dumps({
                        'CFBundleIdentifier': test_id,
                    }))
                    (products / 'suite.xctestrun').write_bytes(plistlib.dumps({
                        'TestConfigurations': [{'TestTargets': [{
                            'BlueprintName': 'KoechoUITests',
                            'UITargetAppPath': '__TESTROOT__/Debug/Koecho.app',
                            'TestHostBundleIdentifier': test_id + '.xctrunner',
                        }]}],
                    }))
                    normal_executable = str(normal_app / 'Contents/MacOS/Koecho')
                    test_executable = str(test_app / 'Contents/MacOS/Koecho')
                    command = normal_executable
                    if launch != 'installed':
                        command += ' -AppleLanguages (en) --fixture argument  with spaces'
                    normal = {'group': 1, 'started': 'first launch', 'command': command}
                    dedicated = {'group': 1, 'started': 'test launch', 'command': test_executable}
                    unrelated = {'group': 1, 'started': 'unrelated launch',
                                 'command': f'/bin/echo {normal_executable}'}
                    before = {100: normal, 200: dedicated}
                    after = {100: normal, 201: dedicated, 300: unrelated}
                    if change == 'appeared':
                        before.pop(100)
                    elif change == 'disappeared':
                        after.pop(100)
                    elif change == 'new PID':
                        after[101] = after.pop(100)
                    elif change == 'new start':
                        after[100] = {**normal, 'started': 'second launch'}
                    executable_paths = {100: normal_executable, 101: normal_executable,
                                        200: test_executable, 201: test_executable, 300: '/bin/echo'}

                    def proc_pidpath(pid, buffer, size):
                        buffer.value = os.fsencode(executable_paths[pid])
                        return len(buffer.value)

                    read_bytes = Path.read_bytes

                    def read_plist(path):
                        if path == normal_app / 'Contents/Info.plist':
                            return plistlib.dumps({'CFBundleIdentifier': regular_id})
                        return read_bytes(path)

                    summary = {'passedTests': 2, 'failedTests': 0, 'skippedTests': 0,
                               'result': 'Passed', 'totalTestCount': 2}
                    libproc = Mock(proc_pidpath=Mock(side_effect=proc_pidpath))
                    with patch.object(verify, 'run_logged', return_value={'success': True}), \
                         patch.object(verify.subprocess, 'run'), \
                         patch.object(verify, 'processes', side_effect=[before, after]), \
                         patch('ctypes.CDLL', return_value=libproc), \
                         patch.object(Path, 'read_bytes', read_plist), \
                         patch.object(verify, 'xcresult', side_effect=[summary, {}]):
                        result = verify.history_ui_tests(['xcrun', 'xcodebuild'], evidence, 10)
                    self.assertEqual(result['success'], change == 'none', result)
                    self.assertEqual(set(result['installed_before']), set(before) - {200})
                    self.assertEqual(set(result['installed_after']), set(after) - {201, 300})

    def test_event_failures_after_display_limit_are_retained(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'events.jsonl'
            rows = [{'kind': 'event', 'payload': {'kind': 'runStarted'}}]
            rows.extend({'kind': 'event', 'payload': {'kind': 'issueRecorded', 'issue': n}}
                        for n in range(150))
            rows.append({'kind': 'event', 'payload': {'kind': 'runEnded', 'messages': [
                {'symbol': 'fail', 'text': 'Test run with 151 tests failed.'}]}})
            path.write_text('\n'.join(json.dumps(r) for r in rows))
            summary = verify.package_summary(path)
            self.assertEqual(summary['total'], 151)
            self.assertEqual(len(summary['failures']), 151)
            self.assertTrue(summary['complete'])

    def test_timeout_and_nonzero_exit_are_not_success(self):
        with tempfile.TemporaryDirectory() as directory:
            evidence = Path(directory)
            timed = verify.run_logged([sys.executable, '-c', 'import time; time.sleep(60)'], evidence, .1)
            self.assertFalse(timed['success'])
            self.assertTrue(timed['timeout'])
            self.assertFalse(timed['remaining'])
            failed = verify.run_logged([sys.executable, '-c', 'raise SystemExit(7)'], evidence, 5)
            self.assertFalse(failed['success'])
            self.assertEqual(failed['exit_code'], 7)


class FormalTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory()
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.inputs = self.root / 'specs/input-panel'
        self.inputs.mkdir(parents=True)
        self.model = self.inputs / 'Model.tla'
        self.model.write_text('original\n')
        (self.inputs / 'verify.py').write_text('fixture runner\n')
        self.record = self.inputs / 'verified-inputs.sha256'
        self.git('init', '-q')
        self.git('add', 'specs/input-panel')
        for name, value in (('ROOT', self.root), ('HELPER_TEST_DIRECTORIES', ()), ('CHECK_GATES', ()),
                            ('check_surfaces', Mock(return_value={'success': True})),
                            ('check_docs_links', Mock(return_value={'success': True})),
                            ('check_adr_references', Mock(return_value={'success': True})),
                            ('source_rules', Mock(return_value={'success': True})),
                            ('check_comment_budget', Mock(return_value={'success': True}))):
            patcher = patch.object(verify, name, value)
            patcher.start()
            self.addCleanup(patcher.stop)
        self.runner = Mock(return_value={'success': True})
        patcher = patch.object(verify, 'run_logged', self.runner)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.invoke('formal', 'initial')
        self.git('add', 'specs/input-panel')
        self.commit()
        self.original_record = self.record.read_text()
        self.runner.reset_mock()

    def git(self, *args):
        subprocess.run(['git', '-c', 'user.name=Test', '-c', 'user.email=test@example.com',
                        '-c', 'commit.gpgsign=false', *args], cwd=self.root, check=True)

    def commit(self):
        self.git('commit', '-qm', 'fixture')

    def invoke(self, action, run, *args):
        with patch.object(sys, 'argv', ['verify.py', action, '--run', run, *args]), \
             patch.object(sys, 'stdout', io.StringIO()), self.assertRaises(SystemExit) as exit_result:
            invoke_without_xcode_check()
        result = json.loads((self.root / '.tmp/verification/cli' / run / 'result.json').read_text())
        self.assertEqual(exit_result.exception.code, 0 if result['success'] else 1)
        if action == 'check':
            return next(step for step in result['steps'] if step['step'] == 'formal')
        return result

    def test_matching_inputs_skip_even_if_working_tree_is_dirty(self):
        self.assertTrue(self.invoke('check', 'clean')['success'])
        (self.inputs / 'untracked.tla').write_text('untracked\n')
        result = self.invoke('check', 'dirty')
        self.assertTrue(result['success'])
        self.assertEqual(result['message'], '通した入力と同じ')
        self.runner.assert_not_called()
        self.assertEqual(self.record.read_text(), self.original_record)

    def test_dirty_mismatch_runs_suite_then_skips_on_repeat(self):
        self.model.write_text('working tree edit\n')

        def verify_snapshot(command, evidence, timeout):
            self.assertEqual(timeout, 2400)
            self.assertEqual(Path(command[-1]).with_name('Model.tla').read_text(), 'working tree edit\n')
            return {'success': True}

        self.runner.side_effect = verify_snapshot
        result = self.invoke('check', 'dirty', '--timeout', '1')
        self.assertTrue(result['success'])
        self.assertEqual(self.record.read_text(), result['inputs_sha256'] + '\n')
        self.assertNotEqual(self.record.read_text(), self.original_record)
        self.assertTrue(self.invoke('check', 'repeat')['success'])
        self.runner.assert_called_once()

    def test_clean_mismatch_fails_until_explicitly_verified(self):
        self.git('mv', 'specs/input-panel/Model.tla', 'specs/input-panel/Renamed.tla')
        self.commit()
        result = self.invoke('check', 'clean-mismatch')
        self.assertFalse(result['success'])
        self.assertIn('通した記録が無い', result['message'])
        self.assertEqual(self.record.read_text(), self.original_record)
        self.runner.assert_not_called()

        result = self.invoke('formal', 'recovery')
        self.assertTrue(result['success'])
        self.assertEqual(self.runner.call_args.args[2], 2400)
        self.assertEqual(self.record.read_text(), result['inputs_sha256'] + '\n')
        self.assertNotEqual(self.record.read_text(), self.original_record)
        self.assertTrue(self.invoke('check', 'after-recovery')['success'])
        self.runner.assert_called_once()
        self.assertTrue(self.invoke('formal', 'force-matching', '--timeout', '7')['success'])
        self.assertEqual(self.runner.call_args.args[2], 7)
        self.assertEqual(self.runner.call_count, 2)

    def test_failure_or_timeout_preserves_record(self):
        self.model.write_text('working tree edit\n')
        for timed_out in (False, True):
            with self.subTest(timed_out=timed_out):
                self.runner.return_value = {'success': False, 'timeout': timed_out}
                result = self.invoke('check', f'failure-{timed_out}')
                self.assertFalse(result['success'])
                self.assertEqual(result['verification']['timeout'], timed_out)
                self.assertEqual(self.record.read_text(), self.original_record)

    def test_edit_during_successful_run_preserves_record(self):
        self.model.write_text('first edit\n')

        def edit_during_run(command, evidence, timeout):
            self.model.write_text('second edit\n')
            self.assertEqual(Path(command[-1]).with_name('Model.tla').read_text(), 'first edit\n')
            return {'success': True}

        self.runner.side_effect = edit_during_run
        self.assertFalse(self.invoke('check', 'edit-during-run')['success'])
        self.assertEqual(self.record.read_text(), self.original_record)


class CatalogTests(unittest.TestCase):
    def test_build_and_strings_sync_only_the_resolved_koecho_extraction(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            catalog = root / 'Koecho/Localizable.xcstrings'
            catalog.parent.mkdir()
            catalog.write_text('{"strings": {}}')
            (catalog.parent / 'Active.swift').touch()
            old = root / 'Library/Developer/Xcode/DerivedData/Koecho-old'
            old_objects = old / 'Build/Intermediates.noindex/Koecho.build/Debug/Koecho.build/Objects-normal'
            actual_objects = root / 'custom intermediates/Objects-normal'
            for objects in (old_objects, actual_objects):
                (objects / 'arm64').mkdir(parents=True)
                for filename in ('Active', 'Deleted', 'ExtractedAppShortcutsMetadata'):
                    (objects / 'arm64' / (filename + '.stringsdata')).write_text(str(objects))
            stale_arch = actual_objects / 'x86_64'
            stale_arch.mkdir()
            (stale_arch / 'Active.stringsdata').write_text('previous build')
            (stale_arch / 'ExtractedAppShortcutsMetadata.stringsdata').write_text('previous build')
            (old / 'info.plist').write_bytes(plistlib.dumps({
                'WorkspacePath': str(root / 'Koecho.xcodeproj')}))
            settings = [
                {'target': 'KoechoTests', 'buildSettings': {'OBJECT_FILE_DIR_normal': str(old_objects)}},
                {'target': 'Koecho', 'buildSettings': {
                    'OBJECT_FILE_DIR_normal': str(actual_objects), 'ARCHS': 'arm64'}},
            ]
            expected = [actual_objects / 'arm64' / filename for filename in (
                'Active.stringsdata', 'ExtractedAppShortcutsMetadata.stringsdata')]
            build = ['xcrun', 'xcodebuild', '-project', str(root / 'Koecho.xcodeproj'), '-scheme', 'Koecho',
                     '-configuration', 'Debug', '-destination', 'platform=macOS', 'build']

            for action, arguments in (('build', ['--run', 'strings-build']), ('strings', [])):
                with self.subTest(action=action), patch.object(verify, 'ROOT', root), \
                     patch.object(verify, 'CATALOG', catalog), patch.object(Path, 'home', return_value=root), \
                     patch.object(sys, 'argv', ['verify.py', action, *arguments]), \
                     patch.object(sys, 'stdout', io.StringIO()), \
                     patch.object(verify, 'run_logged', return_value={'success': True}) as run_build, \
                     patch.object(verify.subprocess, 'check_output', return_value=json.dumps(settings)) as query, \
                     patch.object(verify.subprocess, 'run') as sync:
                    with self.assertRaises(SystemExit) as result:
                        invoke_without_xcode_check()
                    self.assertEqual(result.exception.code, 0)
                    sync.assert_called_once()
                    command = sync.call_args.args[0]
                    self.assertEqual(command[:3], ['xcrun', 'xcstringstool', 'sync'])
                    self.assertEqual(command[4:], [item for path in expected for item in ('--stringsdata', str(path))])
                    query.assert_called_once()
                    self.assertEqual(query.call_args.args[0], [*build, '-showBuildSettings', '-json'])
                    if action == 'build':
                        self.assertEqual(run_build.call_args.args[0], build)
                    else:
                        run_build.assert_not_called()

    def test_build_rejects_catalog_when_old_extraction_hides_a_new_key(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            catalog = root / 'Koecho/Localizable.xcstrings'
            catalog.parent.mkdir()
            catalog.write_text('{"strings": {}}')
            (catalog.parent / 'Active.swift').touch()
            old = root / 'Library/Developer/Xcode/DerivedData/Koecho-old'
            old_objects = old / 'Build/Intermediates.noindex/Koecho.build/Debug/Koecho.build/Objects-normal'
            actual_objects = root / 'custom intermediates/Objects-normal'
            new_key = 'Extracted from the current build'
            for objects, keys in ((old_objects, {}), (actual_objects, {new_key: {'shouldTranslate': False}})):
                file = objects / 'arm64/Active.stringsdata'
                file.parent.mkdir(parents=True)
                file.write_text(json.dumps(keys))
            (old / 'info.plist').write_bytes(plistlib.dumps({'WorkspacePath': str(root / 'Koecho.xcodeproj')}))
            settings = [{'target': 'Koecho', 'buildSettings': {
                'OBJECT_FILE_DIR_normal': str(actual_objects), 'ARCHS': 'arm64'}}]

            def run_catalog_tool(command, **kwargs):
                if command[:2] == ['xcrun', 'swift']:
                    return Mock(stdout=kwargs['input'])
                synced = Path(command[3])
                strings = {}
                for path in command[5::2]:
                    strings.update(json.loads(Path(path).read_text()))
                synced.write_text(json.dumps({'strings': strings}))

            with patch.object(verify, 'ROOT', root), patch.object(verify, 'CATALOG', catalog), \
                 patch.object(Path, 'home', return_value=root), \
                 patch.object(sys, 'argv', ['verify.py', 'build', '--run', 'strings-outdated']), \
                 patch.object(sys, 'stdout', io.StringIO()), \
                 patch.object(verify, 'run_logged', return_value={'success': True}), \
                 patch.object(verify.subprocess, 'check_output', return_value=json.dumps(settings)), \
                 patch.object(verify.subprocess, 'run', side_effect=run_catalog_tool):
                with self.assertRaises(SystemExit) as result:
                    invoke_without_xcode_check()
            self.assertEqual(result.exception.code, 1)
            report = json.loads((root / '.tmp/verification/cli/strings-outdated/result.json').read_text())
            self.assertFalse(report['success'])
            self.assertFalse(report['strings']['success'])
            self.assertEqual(report['strings']['problems'], {'added': [new_key]})

    def test_catalog_problems_require_synced_translated_and_non_stale_strings(self):
        ja = {'localizations': {'ja': {'stringUnit': {'state': 'translated', 'value': 'x'}}}}
        before = {'strings': {'Kept': ja, 'Gone': ja, 'Brand': {'shouldTranslate': False}}}
        after = {'strings': {'Kept': ja, 'Gone': {**ja, 'extractionState': 'stale'},
                             'Brand': {'shouldTranslate': False}, 'New': {}}}
        self.assertEqual(verify.catalog_problems(before, after), {
            'added': ['New'], 'changed': ['Gone'], 'stale': ['Gone'], 'untranslated': ['New']})
        self.assertEqual(verify.catalog_problems(before, before), {})

    def test_synced_catalog_requires_completed_japanese_for_translatable_keys(self):
        def entry(unit):
            return {'localizations': {'ja': {'stringUnit': unit}}}

        synced = {'strings': {
            'Done': entry({'state': 'translated', 'value': '完了'}),
            'Review': entry({'state': 'needs_review', 'value': '古い訳'}),
            'New': entry({'state': 'new', 'value': '要翻訳'}),
            'Blank': entry({'state': 'translated', 'value': ''}),
            'No Value': entry({'state': 'translated'}),
            'Brand': {**entry({'state': 'new'}), 'shouldTranslate': False},
        }}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            catalog = root / 'Localizable.xcstrings'
            catalog.write_text(json.dumps(synced))
            stringsdata = root / 'Objects-normal/arm64/ExtractedAppShortcutsMetadata.stringsdata'
            stringsdata.parent.mkdir(parents=True)
            stringsdata.touch()
            settings = [{'target': 'Koecho', 'buildSettings': {
                'OBJECT_FILE_DIR_normal': str(stringsdata.parent.parent), 'ARCHS': 'arm64'}}]
            with patch.object(verify, 'ROOT', root), patch.object(verify, 'CATALOG', catalog), \
                 patch.object(sys, 'argv', ['verify.py', 'strings']), \
                 patch.object(sys, 'stdout', io.StringIO()) as output, \
                 patch.object(verify.subprocess, 'check_output', return_value=json.dumps(settings)), \
                 patch.object(verify.subprocess, 'run'):
                with self.assertRaises(SystemExit) as result:
                    invoke_without_xcode_check()
            self.assertEqual(result.exception.code, 1)
            report = json.loads(output.getvalue())
            self.assertFalse(report['success'])
            self.assertEqual(report['problems'], {'untranslated': ['Blank', 'New', 'No Value', 'Review']})
            self.assertEqual(json.loads(catalog.read_text()), synced)

    def test_catalog_text_matches_xcode_formatting(self):
        with patch.object(verify.subprocess, 'run', return_value=Mock(stdout='["a", "B"]')):
            text = verify.xcode_catalog_text({'sourceLanguage': 'en', 'strings': {'B': {'x': 'é'}, 'a': {}}})
        self.assertEqual(text, '{\n  "sourceLanguage" : "en",\n  "strings" : {\n    "a" : {\n\n    },\n'
                               '    "B" : {\n      "x" : "é"\n    }\n  }\n}')

    def test_check_runs_every_gate_and_fails_when_any_one_fails(self):
        for failing in ('helper-tests', 'debug-id', 'surfaces', 'docs-links', 'formal', 'source-rules-python',
                        'source-rules-compile', 'source-rules-run', 'comment-budget', 'adr-references',
                        'build', 'package-tests', 'app-tests'):
            with self.subTest(failing=failing), tempfile.TemporaryDirectory() as directory:
                invoked = []

                def run_step(command, **kwargs):
                    step = 'helper-tests' if command[1:4] == ['-B', '-m', 'unittest'] else command[3]
                    invoked.append(step)
                    if step == 'helper-tests':
                        kwargs['stdout'].write('Ran 2 tests\n\nOK\n')
                    return Mock(returncode=1 if step == failing else 0)

                def run_source_rules(command, evidence, timeout):
                    return {'success': failing != f'source-rules-{evidence.name}'}

                with patch.object(verify, 'ROOT', Path(directory)), \
                     patch.object(verify, 'debug_id', return_value={'success': failing != 'debug-id'}), \
                     patch.object(verify, 'check_surfaces', return_value={'success': failing != 'surfaces'}), \
                     patch.object(verify, 'check_docs_links', return_value={'success': failing != 'docs-links'}), \
                     patch.object(verify, 'check_adr_references',
                                  return_value={'success': failing != 'adr-references'}), \
                     patch.object(verify, 'formal', return_value={'success': failing != 'formal'}), \
                     patch.object(verify.subprocess, 'check_output', return_value='/toolchain/usr/bin/swiftc\n'), \
                     patch.object(verify, 'comment_budget', return_value={'success': failing != 'comment-budget'}) as budget, \
                     patch.object(verify, 'run_logged', side_effect=run_source_rules), \
                     patch.object(sys, 'argv', ['verify.py', 'check', '--run', 'all']), \
                     patch.object(sys, 'stdout', io.StringIO()), \
                     patch.object(verify.subprocess, 'run', side_effect=run_step):
                    with self.assertRaises(SystemExit) as exit_result:
                        invoke_without_xcode_check()
                self.assertEqual(exit_result.exception.code, 1)
                self.assertEqual(sorted(set(invoked)), ['app-tests', 'build', 'helper-tests', 'package-tests'])
                self.assertEqual(invoked.count('helper-tests'), len(verify.HELPER_TEST_DIRECTORIES))
                result = json.loads((Path(directory) / '.tmp/verification/cli/all/result.json').read_text())
                source_rules = next(step for step in result['steps'] if step['step'] == 'source-rules')
                self.assertEqual(source_rules['python']['success'], failing != 'source-rules-python')
                self.assertEqual(source_rules['compile']['success'], failing != 'source-rules-compile')
                if failing == 'source-rules-compile':
                    self.assertNotIn('run', source_rules)
                    budget.assert_not_called()
                else:
                    self.assertEqual(source_rules['run']['success'], failing != 'source-rules-run')
                    budget.assert_called_once()
                failed_step = 'source-rules' if failing.startswith('source-rules-') else failing
                expected = {failed_step}
                if failing == 'source-rules-compile':
                    expected.add('comment-budget')
                self.assertEqual(set(result['failed_steps']), expected)

    def test_module_boundaries_reject_core_io_frameworks_and_reexports(self):
        sources = {
            'KoechoCore/Model.swift': 'import Foundation\nimport struct Foundation.Date\n@preconcurrency import os\n',
            'KoechoCore/Audio.swift': 'import Foundation\n@preconcurrency import AVFoundation\nimport Carbon.HIToolbox\n',
            'KoechoPlatform/Panel.swift': 'import AppKit\nimport KoechoCore\n@_exported import KoechoCore\n'
                                          '@_exported public import KoechoCore\n',
            'KoechoCore/Access.swift': 'public import Foundation\npublic import AppKit\n@_spi(Private) internal import Speech\n'
                                       'import Foundation; import CoreAudio\n',
        }
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            for name, text in sources.items():
                path = root / verify.PACKAGE_SOURCES / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(text)
            problems = verify.module_boundary_problems(root)
        self.assertEqual([p['location'].split('Sources/')[1] for p in problems],
                         ['KoechoCore/Access.swift:2', 'KoechoCore/Access.swift:3', 'KoechoCore/Access.swift:4',
                          'KoechoCore/Audio.swift:2', 'KoechoCore/Audio.swift:3',
                          'KoechoPlatform/Panel.swift:3', 'KoechoPlatform/Panel.swift:4'])

    def test_check_fails_on_boundary_problems_or_helper_runs_without_tests(self):
        for failing in ('module-boundaries', 'helper-tests'):
            def run_step(command, **kwargs):
                if command[1:4] == ['-B', '-m', 'unittest']:
                    discovery = command[command.index('-s') + 1]
                    count = 0 if failing == 'helper-tests' and discovery == 'scripts' else 2
                    kwargs['stdout'].write(f'Ran {count} tests\n\nOK\n')
                return Mock(returncode=0)

            with self.subTest(failing=failing), tempfile.TemporaryDirectory() as directory, \
                 patch.object(verify, 'ROOT', Path(directory)), \
                 patch.object(verify, 'debug_id', return_value={'success': True}), \
                 patch.object(verify, 'check_surfaces', return_value={'success': True}), \
                 patch.object(verify, 'check_docs_links', return_value={'success': True}), \
                 patch.object(verify, 'check_adr_references', return_value={'success': True}), \
                 patch.object(verify, 'formal', return_value={'success': True}), \
                 patch.object(verify, 'source_rules', return_value={'success': True}), \
                 patch.object(verify, 'check_comment_budget', return_value={'success': True}), \
                 patch.object(sys, 'argv', ['verify.py', 'check', '--run', 'all']), \
                 patch.object(sys, 'stdout', io.StringIO()), \
                 patch.object(verify.subprocess, 'run', side_effect=run_step):
                source = Path(directory) / verify.PACKAGE_SOURCES / 'KoechoCore/Access.swift'
                source.parent.mkdir(parents=True)
                source.write_text('public import AppKit\n' if failing == 'module-boundaries' else 'import Foundation\n')
                with self.assertRaises(SystemExit) as exit_result:
                    invoke_without_xcode_check()
                self.assertEqual(exit_result.exception.code, 1)
                result = json.loads((Path(directory) / '.tmp/verification/cli/all/result.json').read_text())
                self.assertFalse(result['success'])
                self.assertEqual(result['failed_steps'], [failing])
                failed, = [step for step in result['steps'] if not step['success']]
                if failing == 'module-boundaries':
                    problem, = failed['problems']
                    self.assertEqual(problem['location'], f'{source.relative_to(directory)}:1')
                    self.assertIn('KoechoCore must not import AppKit', problem['fix'])
                else:
                    self.assertEqual(failed['directory'], 'scripts')
                    self.assertEqual(failed['exit_code'], 0)
                    self.assertFalse(failed['tests_ran'])
                    self.assertIn('Ran 0 tests', Path(failed['log']).read_text())

    def test_check_passes_only_when_every_gate_passes(self):
        def run_step(command, **kwargs):
            if command[1:4] == ['-B', '-m', 'unittest']:
                kwargs['stdout'].write('Ran 1 test\n\nOK\n')
            return Mock(returncode=0)

        with tempfile.TemporaryDirectory() as directory, \
             patch.object(verify, 'ROOT', Path(directory)), \
             patch.object(verify, 'debug_id', return_value={'success': True}), \
             patch.object(verify, 'check_surfaces', return_value={'success': True}), \
             patch.object(verify, 'check_docs_links', return_value={'success': True}), \
             patch.object(verify, 'check_adr_references', return_value={'success': True}), \
             patch.object(verify, 'formal', return_value={'success': True}), \
             patch.object(verify, 'source_rules', return_value={'success': True}), \
             patch.object(verify, 'check_comment_budget', return_value={'success': True}), \
             patch.object(sys, 'argv', ['verify.py', 'check', '--run', 'all']), \
             patch.object(sys, 'stdout', io.StringIO()), \
             patch.object(verify.subprocess, 'run', side_effect=run_step):
            with self.assertRaises(SystemExit) as exit_result:
                invoke_without_xcode_check()
        self.assertEqual(exit_result.exception.code, 0)

    def test_debug_id_requires_distinct_comparable_app_bundle_ids(self):
        release_id = 'com.example.Koecho'
        project = {'rootObject': 'project', 'objects': {
            'project': {'targets': ['app']},
            'app': {'name': 'Koecho', 'productType': 'com.apple.product-type.application',
                    'buildConfigurationList': 'app-configurations'},
            'app-configurations': {'buildConfigurations': ['debug', 'release']},
            'debug': {'name': 'Debug', 'buildSettings': {}},
            'release': {'name': 'Release', 'buildSettings': {'PRODUCT_BUNDLE_IDENTIFIER': release_id}},
        }}
        cases = [(release_id + '.Debug', None),
                 (release_id, f'Debug and Release use the same bundle ID: {release_id}'),
                 ('$(inherited)', 'must be a literal bundle ID'),
                 (None, 'Could not compare the Koecho Debug and Release bundle IDs')]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'project.pbxproj'
            for debug_id, error in cases:
                with self.subTest(debug_id=debug_id):
                    project['objects']['debug']['buildSettings'] = (
                        {} if debug_id is None else {'PRODUCT_BUNDLE_IDENTIFIER': debug_id})
                    path.write_bytes(plistlib.dumps(project))
                    result = verify.debug_id(path)
                    if error is None:
                        self.assertTrue(result['success'], result)
                    else:
                        self.assertFalse(result['success'], result)
                        self.assertIn(error, result['message'])


if __name__ == '__main__':
    unittest.main()
