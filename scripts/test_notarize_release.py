import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name('notarize-release.sh')
FAKE_XCODEBUILD = '''#!/usr/bin/python3
import os
from pathlib import Path
import plistlib
import sys

state = Path(os.environ['FAKE_STATE'])
arguments = sys.argv[1:]


def value(flag):
    return Path(arguments[arguments.index(flag) + 1])


if arguments == ['-version']:
    print('Xcode ' + os.environ.get('FAKE_XCODE', '27.3'))
elif arguments[0] == 'archive':
    archive = value('-archivePath')
    archive.mkdir(parents=True)
    source = value('-project').parent
    (archive / 'Info.plist').write_bytes(plistlib.dumps({'ApplicationProperties': {
        'CFBundleShortVersionString': (source / 'version').read_text(), 'CFBundleVersion': '7'}}))
elif arguments[0] == '-exportArchive':
    (state / 'upload.plist').write_bytes(value('-exportOptionsPlist').read_bytes())
elif arguments[0] == '-exportNotarizedApp':
    answers = state / 'answers'
    first, _, rest = answers.read_text().partition('\\n')
    answers.write_text(rest)
    if first != 'ready':
        sys.exit('error: Archive "Koecho.xcarchive" ' + first)
    app = value('-exportPath') / 'Koecho.app'
    app.mkdir(parents=True)
    (app / 'notarized').touch()
'''


class NotarizeReleaseTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        base = Path(directory.name)
        self.root = base / 'repository'
        self.state = base / 'state'
        self.commands = base / 'bin'
        for path in (self.root / 'scripts', self.state, self.commands):
            path.mkdir(parents=True)
        shutil.copy(SCRIPT, self.root / 'scripts')
        (self.commands / 'xcodebuild').write_text(FAKE_XCODEBUILD)
        for name in ('codesign', 'xcrun', 'spctl', 'sleep'):
            (self.commands / name).write_text('#!/bin/sh\n')
        for command in self.commands.iterdir():
            command.chmod(0o755)
        (self.root / '.xcode-version').write_text('27.3\n')
        self.version = self.root / 'version'
        self.version.write_text('1.2.3')
        self.git('init', '-q')
        self.git('config', 'user.email', 'test@example.invalid')
        self.git('config', 'user.name', 'test')
        self.git('add', '.')
        self.git('commit', '-q', '-m', 'release')
        self.git('tag', 'v1.2.3')
        self.zip = self.root / '.tmp/release/v1.2.3/Koecho-1.2.3.zip'

    def git(self, *args):
        subprocess.run(['git', *args], cwd=self.root, check=True)

    def notarize(self, tag='v1.2.3', answers=('ready',), **environment):
        (self.state / 'answers').write_text('\n'.join(answers) + '\n')
        return subprocess.run(
            ['sh', 'scripts/notarize-release.sh', tag], cwd=self.root, capture_output=True, text=True,
            env={**os.environ, 'PATH': f'{self.commands}:{os.environ["PATH"]}',
                 'FAKE_STATE': str(self.state), **environment})

    def uploaded(self):
        return (self.state / 'upload.plist').exists()

    def test_waits_for_apple_and_zips_the_app_built_from_the_tag(self):
        self.version.write_text('9.9.9')
        result = self.notarize(answers=('is processing and not ready for distribution.', 'ready'))
        self.assertEqual(result.returncode, 0, result.stderr)
        options = plistlib.loads((self.state / 'upload.plist').read_bytes())
        self.assertEqual((options['method'], options['destination']), ('developer-id', 'upload'))
        names = subprocess.check_output(['unzip', '-Z1', str(self.zip)], text=True)
        self.assertIn('Koecho.app/notarized', names)

    def test_does_not_upload_when_the_version_differs_from_the_tag(self):
        self.git('tag', 'v1.2.4')
        result = self.notarize('v1.2.4')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('has version 1.2.3', result.stderr)
        self.assertFalse(self.uploaded())

    def test_stops_when_apple_rejects_the_app(self):
        result = self.notarize(answers=('failed notarization.', 'ready'))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('failed notarization', result.stderr)
        self.assertFalse(self.zip.exists())

    def test_does_not_build_with_another_xcode(self):
        result = self.notarize(FAKE_XCODE='99.0')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Expected Xcode 27.3', result.stderr)
        self.assertFalse(self.uploaded())

    def test_keeps_an_app_that_is_already_notarized(self):
        self.assertEqual(self.notarize().returncode, 0)
        before = self.zip.stat().st_mtime_ns
        self.assertNotEqual(self.notarize().returncode, 0)
        self.assertEqual(self.zip.stat().st_mtime_ns, before)


if __name__ == '__main__':
    unittest.main()
