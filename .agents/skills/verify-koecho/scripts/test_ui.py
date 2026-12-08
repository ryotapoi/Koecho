"""Check that a failing clipboard test still releases the in-memory snapshot."""
import contextlib
import io
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

with contextlib.ExitStack() as stack:
    sys.path.insert(0, str(Path(__file__).parent))
    stack.callback(sys.path.pop, 0)
    import ui


class ClipboardTests(unittest.TestCase):
    def test_restore_after_test_failure_or_timeout(self):
        for code, error in [
            ('raise SystemExit(7)', subprocess.CalledProcessError),
            ('import time; time.sleep(60)', subprocess.TimeoutExpired),
        ]:
            with self.subTest(error=error), tempfile.TemporaryDirectory() as folder:
                keeper = Path(folder) / 'keeper'
                keeper.write_text(
                    f'#!{sys.executable}\n'
                    'import sys\n'
                    'print("Clipboard fixture ready", flush=True)\n'
                    'assert sys.stdin.read() == ""\n'
                    'print("Clipboard restored", flush=True)\n'
                )
                keeper.chmod(0o700)
                output = io.StringIO()
                with contextlib.redirect_stdout(output), self.assertRaises(error):
                    ui.with_clipboard(str(keeper), 'verification-seed', [sys.executable, '-c', code], 1)
                self.assertIn('Clipboard restored', output.getvalue())


if __name__ == '__main__':
    unittest.main()
