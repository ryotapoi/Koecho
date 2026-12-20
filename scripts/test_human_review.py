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
        shutil.copy(SCRIPT.with_name('swift_test_inventory.swift'), self.root / 'scripts')
        shutil.copytree(SCRIPT.with_name('source_rules'), self.root / 'scripts/source_rules',
                        ignore=shutil.ignore_patterns('*.py', '__pycache__'))
        (self.root / 'Koecho').mkdir()
        self.source = self.root / 'Koecho/Actors.swift'
        self.source.write_text(
            '@preconcurrency import Foundation\n'
            'struct ActorBox: @unchecked Sendable {}\n'
            'nonisolated(unsafe) var shared = 0\n', encoding='utf-8')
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

    def test_lists_swift_suppression_totals_and_deltas_for_committed_sources(self):
        self.source.write_text(
            'struct ActorBox: @unchecked Sendable {}\n'
            'struct AnotherBox: @unchecked Swift.Sendable {}\n'
            'nonisolated (unsafe) var shared = 0\n'
            '// @preconcurrency import Foundation\n'
            'let message = "@preconcurrency nonisolated(unsafe) @unchecked Sendable"\n',
            encoding='utf-8')
        tests = self.root / 'KoechoUITests'
        tests.mkdir()
        (tests / 'ActorTests.swift').write_text(
            'struct TestBox: @unchecked Sendable {}\n', encoding='utf-8')
        self.git('add', '.')
        self.git('commit', '-q', '-m', 'change')
        result = self.review()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('@unchecked Sendable: 1 -> 3 (+2)', result.stdout)
        self.assertIn('nonisolated(unsafe): 1 -> 1 (+0)', result.stdout)
        self.assertIn('@preconcurrency: 1 -> 0 (-1)', result.stdout)

    def test_lists_swift_suppression_relocations_when_the_total_is_unchanged(self):
        self.source.write_text(
            '@preconcurrency import Foundation\n'
            'struct ActorBox: Sendable {}\n'
            'struct AnotherBox: @unchecked Sendable {}\n'
            'nonisolated(unsafe) var shared = 0\n'
            '// struct CommentedBox: @unchecked Sendable {}\n',
            encoding='utf-8')
        self.git('commit', '-q', '-am', 'relocate exception')
        result = self.review()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('@unchecked Sendable: 1 -> 1 (+0)', result.stdout)
        self.assertIn('-struct ActorBox: @unchecked Sendable {}', result.stdout)
        self.assertIn('+struct AnotherBox: @unchecked Sendable {}', result.stdout)
        self.assertNotIn('+// struct CommentedBox: @unchecked Sendable {}', result.stdout)

    def test_lists_remaining_sections_when_a_swift_file_becomes_a_symlink(self):
        target = self.source.with_name('Shared.swift')
        self.source.rename(target)
        self.source.symlink_to(target.name)
        self.git('add', '.')
        self.git('commit', '-q', '-m', 'use a symlink')
        result = self.review()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('-struct ActorBox: @unchecked Sendable {}', result.stdout)
        self.assertIn('+struct ActorBox: @unchecked Sendable {}', result.stdout)
        self.assertIn('Xcode version and formal specifications (including faults)', result.stdout)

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
