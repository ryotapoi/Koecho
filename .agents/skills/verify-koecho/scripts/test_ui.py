"""Check the verification CLI's ownership and command boundaries."""
import contextlib
import io
from pathlib import Path
import sys
import tempfile
import unittest
from unittest import mock

with contextlib.ExitStack() as stack:
    sys.path.insert(0, str(Path(__file__).parent))
    stack.callback(sys.path.pop, 0)
    import ui


class UITests(unittest.TestCase):
    def test_window_commands_use_the_owned_pid(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            evidence = root / '.tmp/verification/verify-koecho/test-run'
            evidence.mkdir(parents=True)
            (evidence / 'session.json').write_text('{"owned": {}}')
            with mock.patch.object(ui.session, 'ROOT', root), \
                 mock.patch.object(ui.session, 'require_owner') as require_owner, \
                 mock.patch.object(ui.session, 'owned_process', return_value=('12345', {})) as owned_process, \
                 mock.patch.object(ui, 'build_tool', return_value='/tmp/ui'), \
                 mock.patch.object(ui.subprocess, 'run') as run:
                for arguments in [('state',), ('menu', 'list'), ('menu', 'settings'), ('menu', 'panel')]:
                    with self.subTest(arguments=arguments), mock.patch.object(
                        sys, 'argv', ['ui.py', '--run', 'test-run', *arguments]
                    ):
                        ui.main()
                        require_owner.assert_called_with('test-run')
                        owned_process.assert_called_with({'owned': {}})
                        run.assert_called_with(
                            ['/tmp/ui', '12345', str(ui.session.APP), ui.session.BUNDLE, *arguments],
                            check=True, timeout=12)

    def test_removed_commands_are_rejected_before_target_access(self):
        for arguments in [
            ('key', 'text', 'a'), ('body',), ('hotkeys',), ('clipboard', 'test'),
            ('clipboard-equals', 'test'), ('menu', 'cancel'), ('menu', 'quit'),
        ]:
            with self.subTest(arguments=arguments):
                with mock.patch.object(sys, 'argv', ['ui.py', '--run', 'test-run', *arguments]), \
                     mock.patch.object(ui.session, 'require_owner') as require_owner, \
                     contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as error:
                    ui.main()
                self.assertEqual(error.exception.code, 2)
                require_owner.assert_not_called()


if __name__ == '__main__':
    unittest.main()
