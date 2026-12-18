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
        self.first = 'decisions/0002-current.md'
        self.second = 'decisions/0006-current.md'
        self.write(self.first, '# Current\n')
        self.write(self.second, '# Current\n')
        self.golden = self.write('scripts/testdata/adr-files.golden', f'{self.first}\n{self.second}\n')
        self.git('add', '--', self.first, self.second)

    def git(self, *args):
        subprocess.run(['git', *args], cwd=self.root, check=True)

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
        return path

    def test_rejects_retired_number_and_path_in_worktree_files(self):
        first = 'Koecho/Model.swift'
        second = '.agents/skill.md'
        adr = 'ADR ' + '0001'
        path = 'decisions/' + '0038'
        staged = self.write(first, 'clean\n')
        self.git('add', '--', first)
        staged.write_text(f'clean\n{adr}\n', encoding='utf-8')
        self.write(second, f'[reason](../{path}-retired.md)\n')
        result = check_adr_references(self.root)
        self.assertFalse(result['success'])
        self.assertTrue(result['golden']['success'])
        self.assertEqual([(item['location'], item['reference']) for item in result['problems']],
                         [(f'{second}:1', path), (f'{first}:2', adr)])

    def test_accepts_current_and_ignores_backlog_and_untracked_ignored_files(self):
        self.write('AGENTS.md', f'[decisions/](decisions/) [ADR 0002]({self.first})\n')
        retired = 'ADR ' + '0001\n'
        self.write('backlog/backlog.md', retired)
        self.write('docs/ignored.md', retired)
        self.write('.gitignore', 'ignored.md\n')
        self.assertTrue(check_adr_references(self.root)['success'])

    def test_rejects_additions_in_both_modes_and_preserves_golden(self):
        original = self.golden.read_bytes()
        added = 'decisions/0041-added.md'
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
