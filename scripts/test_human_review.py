from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().with_name('human-review.sh')


class HumanReviewTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git('init', '-q')
        self.git('config', 'user.email', 'test@example.invalid')
        self.git('config', 'user.name', 'test')
        (self.root / 'scripts/testdata').mkdir(parents=True)
        shutil.copy(SCRIPT, self.root / 'scripts/human-review.sh')
        self.golden = self.root / 'scripts/testdata/surface.golden'
        self.golden.write_text('before\n', encoding='utf-8')
        self.git('add', '.')
        self.git('commit', '-q', '-m', 'base')
        self.git('tag', 'v1')

    def git(self, *args):
        subprocess.run(['git', *args], cwd=self.root, check=True)

    def review(self):
        return subprocess.run(['sh', 'scripts/human-review.sh', 'v1'], cwd=self.root,
                              capture_output=True, text=True)

    def test_lists_committed_golden_changes_when_the_tree_is_clean(self):
        self.golden.write_text('after\n', encoding='utf-8')
        self.git('commit', '-q', '-am', 'change')
        result = self.review()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('-before\n+after\n', result.stdout)

    def test_stops_without_a_list_when_tracked_or_untracked_changes_remain(self):
        for change in (lambda: self.golden.write_text('after\n', encoding='utf-8'),
                       lambda: (self.root / 'new.golden').write_text('new\n', encoding='utf-8')):
            with self.subTest(change=change):
                self.git('reset', '-q', '--hard')
                self.git('clean', '-qfd')
                change()
                result = self.review()
                self.assertEqual(result.returncode, 1)
                self.assertEqual(result.stdout, '')
                self.assertIn('Commit or stash', result.stderr)


if __name__ == '__main__':
    unittest.main()
