import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from adr_references import check_adr_references


class AdrReferencesTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git('init', '-q')
        environment = patch.dict(os.environ, KOECHO_UPDATE_GOLDEN='0')
        environment.start()
        self.addCleanup(environment.stop)
        self.first = 'decisions/' + '0002-current.md'
        self.second = 'decisions/' + '0006-current.md'
        self.write(self.first, '# Current\n')
        self.write(self.second, '# Current\n')
        self.golden = self.write('scripts/testdata/adr-files.golden', f'{self.first}\n{self.second}\n')
        self.git('add', '--', self.first, self.second, self.golden.relative_to(self.root))

    def git(self, *args):
        subprocess.run(['git', *args], cwd=self.root, check=True)

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
        return path

    def test_rejects_current_retired_and_unknown_numbers_in_worktree_files(self):
        tracked = 'Koecho/Model.swift'
        untracked = '.agents/skill.md'
        numbers = ('0002', '0001', '0999')
        labels = [f'ADR {number}' for number in numbers]
        paths = [f'decisions/{number}' for number in numbers]
        staged = self.write(tracked, 'clean\n')
        self.git('add', '--', tracked)
        staged.write_text('clean\n' + '\n'.join(labels) + '\n', encoding='utf-8')
        self.write(untracked, ''.join(f'[reason](../{path}-reason.md)\n' for path in paths))

        result = check_adr_references(self.root)

        self.assertFalse(result['success'])
        self.assertTrue(result['golden']['success'])
        self.assertEqual(result['problems'], [
            {'location': f'{name}:{line}', 'reference': reference,
             'fix': 'Remove the numbered ADR reference.'}
            for name, start, references in ((untracked, 1, paths), (tracked, 2, labels))
            for line, reference in enumerate(references, start)
        ])

    def test_accepts_directory_link_and_ignores_backlog_and_untracked_ignored_files(self):
        self.write('AGENTS.md', '[decisions/](decisions/)\n')
        reference = 'ADR ' + '0001\n'
        self.write('backlog/backlog.md', reference)
        self.write('docs/ignored.md', reference)
        self.write('.gitignore', 'ignored.md\n')
        self.git('add', '--', 'backlog/backlog.md')
        result = check_adr_references(self.root)
        self.assertEqual(result['problems'], [])
        self.assertTrue(result['golden']['success'])
        self.assertTrue(result['success'])

    def test_rejects_additions_in_both_modes_and_preserves_golden(self):
        original = self.golden.read_bytes()
        added = 'decisions/' + '0041-added.md'
        self.write(added, '# Added\n')
        (self.root / self.first).unlink()
        for update in ('0', '1'):
            with self.subTest(update=update), patch.dict(os.environ, KOECHO_UPDATE_GOLDEN=update):
                result = check_adr_references(self.root)
                self.assertFalse(result['success'])
                self.assertEqual(result['golden']['added'], [added])
                self.assertEqual(self.golden.read_bytes(), original)

    def test_detects_a_removed_tracked_adr_and_updates_golden_only_in_update_mode(self):
        original = self.golden.read_bytes()
        (self.root / self.first).unlink()
        result = check_adr_references(self.root)
        self.assertFalse(result['success'])
        self.assertIn(f'-{self.first}', result['golden']['diff'])
        self.assertEqual(self.golden.read_bytes(), original)
        with patch.dict(os.environ, KOECHO_UPDATE_GOLDEN='1'):
            self.assertTrue(check_adr_references(self.root)['success'])
        self.assertEqual(self.golden.read_text(encoding='utf-8'), f'{self.second}\n')
        self.assertTrue(check_adr_references(self.root)['success'])
