import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import unittest
from unittest import mock

SPEC = importlib.util.spec_from_file_location('session', Path(__file__).with_name('session.py'))
session = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(session)


class ProcessListingTests(unittest.TestCase):
    def test_processes_reads_real_ps_across_parent_locales(self):
        with tempfile.TemporaryDirectory() as directory:
            executable = Path(directory) / '検証プロセス'
            executable.symlink_to('/bin/sleep')
            with subprocess.Popen([str(executable), '30']) as child:
                try:
                    for locale in ('C', 'ja_JP.UTF-8'):
                        with self.subTest(locale=locale), mock.patch.object(session, 'EXE', executable), \
                             mock.patch.dict(os.environ, {'LANG': locale, 'LC_ALL': locale}):
                            found = session.processes()
                            self.assertEqual(os.environ['LANG'], locale)
                            self.assertEqual(os.environ['LC_ALL'], locale)
                            self.assertEqual(found[str(child.pid)]['command'], f'{executable} 30')
                            started = time.strptime(found[str(child.pid)]['started'], '%a %b %d %H:%M:%S %Y')
                            self.assertLess(abs(time.mktime(started) - time.time()), 60)
                finally:
                    child.kill()


class SessionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.scratch = self.root / '.tmp/verify-koecho'
        self.scratch.mkdir(parents=True)
        self.run = 'test-run'
        (self.scratch / 'owner.json').write_text(json.dumps({'run': self.run}))
        self.evidence = self.root / '.tmp/verification/verify-koecho' / self.run
        self.evidence.mkdir(parents=True)
        self.state_file = self.evidence / 'session.json'
        self.process = {'started': time.strftime('%a %b %d %H:%M:%S %Y'), 'command': str(session.EXE)}
        self.owned = {'12345': self.process}
        self.patch_root = mock.patch.object(session, 'ROOT', self.root)
        self.patch_scratch = mock.patch.object(session, 'SCRATCH', self.scratch)
        self.patch_root.start()
        self.patch_scratch.start()
        self.addCleanup(self.patch_root.stop)
        self.addCleanup(self.patch_scratch.stop)

    def state(self, **values):
        data = {'owned': {}, 'prepared_at': time.time() - 1}
        data.update(values)
        self.state_file.write_text(json.dumps(data))
        return data

    def run_action(self, action, *options):
        with mock.patch.object(sys, 'argv', ['session.py', action, '--run', self.run, *options]):
            with contextlib.redirect_stdout(io.StringIO()):
                session.main()

    def saved(self):
        return json.loads(self.state_file.read_text())

    def test_signature_failure_keeps_owned_process_for_cleanup(self):
        self.state()
        running = dict(self.owned)

        def terminate(pid, sig):
            self.assertEqual(pid, 12345)
            self.assertEqual(sig, session.signal.SIGTERM)
            running.clear()

        with mock.patch.object(session, 'processes', side_effect=lambda: dict(running)), \
             mock.patch.object(session, 'identity', side_effect=RuntimeError('bad signature')), \
             mock.patch.object(session.os, 'kill', side_effect=terminate) as kill:
            with self.assertRaisesRegex(RuntimeError, 'bad signature'):
                self.run_action('adopt')
            self.assertEqual(self.saved()['owned'], self.owned)
            self.assertNotIn('identity', self.saved())
            with self.assertRaisesRegex(AssertionError, 'Identification incomplete'):
                self.run_action('doctor')
            self.run_action('cleanup')
            kill.assert_called_once()
        self.assertIn('cleanup', self.saved())

    def test_unowned_residue_rejects_cleanup_and_retains_scratch(self):
        self.state(cleanup='previous success', build_retained=False)
        with mock.patch.object(session, 'processes', return_value=self.owned), \
             mock.patch.object(session.os, 'kill') as kill:
            with self.assertRaisesRegex(AssertionError, 'Verification process remains'):
                self.run_action('cleanup', '--remove-build')
            kill.assert_not_called()
        saved = self.saved()
        self.assertNotIn('cleanup', saved)
        self.assertNotIn('build_retained', saved)
        self.assertIn('Verification process remains', saved['cleanup_error'])
        self.assertTrue(self.scratch.exists())

    def test_owned_process_stops_and_build_is_removed(self):
        self.state(owned=self.owned)
        running = dict(self.owned)

        def terminate(pid, sig):
            running.clear()

        with mock.patch.object(session, 'processes', side_effect=lambda: dict(running)), \
             mock.patch.object(session.os, 'kill', side_effect=terminate) as kill:
            self.run_action('cleanup', '--remove-build')
            kill.assert_called_once_with(12345, session.signal.SIGTERM)
        saved = self.saved()
        self.assertIn('cleanup', saved)
        self.assertFalse(saved['build_retained'])
        self.assertNotIn('cleanup_error', saved)
        self.assertFalse(self.scratch.exists())

    def test_process_disappearing_during_cleanup_releases_ownership(self):
        self.state(owned=self.owned)
        running = dict(self.owned)

        def disappear(pid, sig):
            del running[str(pid)]
            raise ProcessLookupError(pid)

        with mock.patch.object(session, 'processes', side_effect=lambda: dict(running)), \
             mock.patch.object(session.os, 'kill', side_effect=disappear):
            self.run_action('cleanup')

        saved = self.saved()
        self.assertIn('cleanup', saved)
        self.assertTrue(saved['build_retained'])
        self.assertNotIn('cleanup_error', saved)
        self.assertTrue(self.scratch.is_dir())
        self.assertFalse((self.scratch / 'owner.json').exists())

    def test_process_query_failure_clears_prior_success(self):
        self.state(owned=self.owned, cleanup='previous success', build_retained=False)
        with mock.patch.object(session, 'processes', side_effect=RuntimeError('ps failed')), \
             mock.patch.object(session.os, 'kill') as kill:
            with self.assertRaisesRegex(RuntimeError, 'ps failed'):
                self.run_action('cleanup', '--remove-build')
            kill.assert_not_called()
        saved = self.saved()
        self.assertNotIn('cleanup', saved)
        self.assertNotIn('build_retained', saved)
        self.assertEqual(saved['cleanup_error'], 'ps failed')
        self.assertTrue(self.scratch.exists())

    def test_owned_process_timeout_records_failure(self):
        self.state(owned=self.owned, cleanup='previous success')
        with mock.patch.object(session, 'processes', return_value=self.owned), \
             mock.patch.object(session.os, 'kill') as kill, \
             mock.patch.object(session.time, 'monotonic', side_effect=[0, 6]):
            with self.assertRaisesRegex(AssertionError, 'Verification process remains'):
                self.run_action('cleanup')
            kill.assert_called_once_with(12345, session.signal.SIGTERM)
        saved = self.saved()
        self.assertNotIn('cleanup', saved)
        self.assertIn('Verification process remains', saved['cleanup_error'])
        self.assertTrue(self.scratch.exists())

    def test_prepare_allows_existing_normal_history(self):
        history = self.root / 'Library/Application Support/com.ryotapoi.koecho/history.json'
        history.parent.mkdir(parents=True)
        history.write_text('normal history fixture')
        self.evidence.rmdir()
        (self.scratch / 'owner.json').unlink()
        with mock.patch.object(session, 'processes', return_value={}), \
             mock.patch.object(Path, 'home', return_value=self.root):
            self.run_action('prepare')
        self.assertFalse(self.saved()['build_only'])
        self.assertEqual(history.read_text(), 'normal history fixture')

    def test_cleanup_after_interrupted_prepare_releases_build_for_next_run(self):
        evidence = self.evidence / 'build.log'
        evidence.write_text('retained evidence')
        build = self.scratch / 'DerivedData'
        build.mkdir()

        with mock.patch.object(session, 'processes', return_value={}), \
             mock.patch.object(session.os, 'kill') as kill:
            self.run_action('cleanup')
            self.assertFalse((self.scratch / 'owner.json').exists())
            self.assertTrue(self.saved()['build_retained'])
            self.assertTrue(build.is_dir())
            self.assertEqual(evidence.read_text(), 'retained evidence')
            self.run = 'next-run'
            self.run_action('prepare')
            kill.assert_not_called()
        self.assertEqual(json.loads((self.scratch / 'owner.json').read_text())['run'], self.run)

    def test_cleanup_recovers_truncated_owner_without_removing_build(self):
        self.state(owned=self.owned)
        marker = self.scratch / 'owner.json'
        build = self.scratch / 'DerivedData'
        build.mkdir()
        prepared_run = self.run
        for index, content in enumerate(('', '{"run":')):
            with self.subTest(content=content):
                self.run = prepared_run
                marker.write_text(content)
                with mock.patch.object(session, 'processes', return_value={}), \
                     mock.patch.object(session.os, 'kill') as kill:
                    self.run_action('cleanup', '--remove-build')
                    kill.assert_not_called()
                    self.assertFalse(marker.exists())
                    self.assertTrue(build.is_dir())
                    self.assertTrue(self.saved()['build_retained'])
                    self.assertIn('unreadable owner record released', self.saved()['cleanup'])
                    self.run = f'next-run-{index}'
                    self.run_action('prepare')
                self.assertEqual(json.loads(marker.read_text()), {'run': self.run, 'root': str(self.root)})

    def test_corrupt_owner_survives_residual_process_or_failed_query(self):
        self.state(owned=self.owned)
        marker = self.scratch / 'owner.json'
        marker.write_text('')
        for running, failure, expected_error in (
            (self.owned, None, AssertionError),
            ({}, RuntimeError('ps failed'), RuntimeError),
        ):
            with self.subTest(running=running), \
                 mock.patch.object(session, 'processes', return_value=running, side_effect=failure), \
                 mock.patch.object(session.os, 'kill') as kill:
                with self.assertRaises(expected_error):
                    self.run_action('cleanup', '--remove-build')
                kill.assert_not_called()
            self.assertEqual(marker.read_text(), '')
            self.assertIn('cleanup_error', self.saved())
            self.assertNotIn('cleanup', self.saved())

    def test_prepare_does_not_publish_incomplete_owner(self):
        marker = self.scratch / 'owner.json'
        marker.unlink()
        write_text = Path.write_text

        def interrupt_owner_write(path, data):
            if path.name == marker.name:
                write_text(path, data[:1])
                self.assertFalse(marker.exists())
                raise KeyboardInterrupt
            return write_text(path, data)

        for action in ('prepare', 'prepare-build'):
            with self.subTest(action=action):
                self.run = action
                with mock.patch.object(session, 'processes', return_value={}), \
                     mock.patch.object(Path, 'write_text', autospec=True, side_effect=interrupt_owner_write):
                    with self.assertRaises(KeyboardInterrupt):
                        self.run_action(action)
                self.assertFalse(marker.exists())
                self.assertTrue((self.evidence.parent / self.run / 'session.json').is_file())

    def test_prepare_does_not_overwrite_owner_published_by_competitor(self):
        marker = self.scratch / 'owner.json'
        marker.unlink()
        competitor = {'run': 'competing-run', 'root': str(self.root)}
        write_text = Path.write_text

        def publish_competitor(path, data):
            result = write_text(path, data)
            if path.name == marker.name and path != marker:
                write_text(marker, json.dumps(competitor))
            return result

        self.run = 'losing-run'
        with mock.patch.object(session, 'processes', return_value={}), \
             mock.patch.object(Path, 'write_text', autospec=True, side_effect=publish_competitor):
            with self.assertRaises(FileExistsError):
                self.run_action('prepare')
        self.assertEqual(json.loads(marker.read_text()), competitor)

    def test_cleanup_refuses_to_release_an_owner_published_while_it_waited(self):
        self.state(owned=self.owned)
        marker = self.scratch / 'owner.json'
        marker.write_text('')
        competitor = {'run': 'competing-run', 'root': str(self.root)}
        flock = session.fcntl.flock

        def acquire_after_new_prepare(fd, operation):
            marker.unlink()
            marker.write_text(json.dumps(competitor))
            flock(fd, operation)

        with mock.patch.object(session.fcntl, 'flock', side_effect=acquire_after_new_prepare), \
             mock.patch.object(session, 'processes', return_value={}), \
             mock.patch.object(session.os, 'kill') as kill:
            with self.assertRaises(AssertionError):
                self.run_action('cleanup', '--remove-build')
            kill.assert_not_called()
        self.assertEqual(json.loads(marker.read_text()), competitor)

    def test_interrupted_session_write_keeps_partial_state_unpublished(self):
        (self.scratch / 'owner.json').unlink()
        write_text = Path.write_text

        def interrupt_write(path, data):
            write_text(path, data[:1])
            raise KeyboardInterrupt

        for action in ('prepare', 'prepare-build'):
            with self.subTest(action=action):
                self.run = action
                with mock.patch.object(session, 'processes', return_value={}), \
                     mock.patch.object(Path, 'write_text', autospec=True, side_effect=interrupt_write):
                    with self.assertRaises(KeyboardInterrupt):
                        self.run_action(action)
                self.assertFalse((self.evidence.parent / self.run / 'session.json').exists())
                self.assertFalse((self.scratch / 'owner.json').exists())

    def test_interrupted_launch_recovers_through_adopt_and_cleanup(self):
        started = int(time.time())
        self.process['started'] = time.strftime('%a %b %d %H:%M:%S %Y', time.localtime(started))
        self.state(prepared_at=started - 60, launch={'requested_at': started + 0.5})
        running = dict(self.owned)

        def terminate(pid, sig):
            running.clear()

        with mock.patch.object(session, 'processes', side_effect=lambda: dict(running)), \
             mock.patch.object(session, 'identity', return_value={'requirement': 'fixture'}), \
             mock.patch.object(session.os, 'kill', side_effect=terminate) as kill:
            with self.assertRaisesRegex(AssertionError, 'Verification process remains'):
                self.run_action('cleanup', '--remove-build')
            kill.assert_not_called()
            self.run_action('adopt')
            self.assertEqual(self.saved()['owned'], self.owned)
            self.run_action('cleanup', '--remove-build')
            kill.assert_called_once_with(12345, session.signal.SIGTERM)
            self.assertFalse(self.scratch.exists())
            self.assertFalse(self.saved()['build_retained'])
            self.run = 'next-run'
            self.run_action('prepare')
        self.assertEqual(json.loads((self.scratch / 'owner.json').read_text())['run'], self.run)

    def test_adopt_rejects_process_started_between_prepare_and_launch_request(self):
        started = int(time.time())
        self.process['started'] = time.strftime('%a %b %d %H:%M:%S %Y', time.localtime(started))
        self.state(prepared_at=started - 60, launch={'requested_at': started + 1})
        with mock.patch.object(session, 'processes', return_value=self.owned), \
             mock.patch.object(session, 'identity', return_value={'requirement': 'fixture'}), \
             mock.patch.object(session.os, 'kill') as kill:
            with self.assertRaisesRegex(AssertionError, 'Process predates'):
                self.run_action('adopt')
            with self.assertRaisesRegex(AssertionError, 'Verification process remains'):
                self.run_action('cleanup', '--remove-build')
            kill.assert_not_called()
        self.assertEqual(self.saved()['owned'], {})
        self.assertTrue((self.scratch / 'owner.json').exists())

    def test_missing_session_does_not_authorize_cleanup(self):
        marker = self.scratch / 'owner.json'
        for owner, processes, error in (
            (self.run, self.owned, 'Verification process remains'),
            ('another-run', {}, 'another run'),
        ):
            with self.subTest(owner=owner):
                marker.write_text(json.dumps({'run': owner}))
                with mock.patch.object(session, 'processes', return_value=processes), \
                     mock.patch.object(session.os, 'kill') as kill:
                    with self.assertRaisesRegex(AssertionError, error):
                        self.run_action('cleanup', '--remove-build')
                    kill.assert_not_called()
                self.assertEqual(json.loads(marker.read_text())['run'], owner)

    def test_build_only_rejects_adoption(self):
        self.state(build_only=True)
        with mock.patch.object(session, 'processes', return_value=self.owned):
            with self.assertRaisesRegex(AssertionError, 'Build-only'):
                self.run_action('adopt')
        self.assertEqual(self.saved()['owned'], {})

    def test_plan_does_not_override_history_setting(self):
        with mock.patch.object(sys, 'argv', ['session.py', 'plan']):
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                session.main()
        self.assertEqual(json.loads(output.getvalue())['launchArgs'], ['-voiceInputMode', 'off'])

    def test_other_run_build_cannot_be_removed(self):
        self.state()
        (self.scratch / 'owner.json').write_text(json.dumps({'run': 'another-run'}))
        with mock.patch.object(session, 'processes', return_value={}):
            with self.assertRaisesRegex(AssertionError, 'another run'):
                self.run_action('cleanup', '--remove-build')
        self.assertTrue(self.scratch.exists())
        self.assertIn('cleanup_error', self.saved())


if __name__ == '__main__':
    unittest.main()
