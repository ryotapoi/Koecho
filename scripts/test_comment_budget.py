import json
from pathlib import Path
import tempfile
import unittest

from comment_budget import python_comment_lines, reconcile_budget, shell_comment_lines, tla_comment_lines


class CommentCountingTests(unittest.TestCase):
    def test_python_docstrings_and_comments_count_each_physical_line_once(self):
        source = '''#!/usr/bin/env python3
"""Module docstring with # inside

closing quotes."""  # same line
plain = """Ordinary string
# still inside it
"""
class Example:
    ("Class docstring")
    async def run(self):
        """Method docstring"""
        unused = "# in a string"  # count
        return unused
# CHANGE-VERIFY: Demonstrate that the token is excluded.
'''
        with tempfile.TemporaryDirectory() as directory:
            fixture = Path(directory) / 'fixture.py'
            fixture.write_text(source, encoding='utf-8')
            self.assertEqual(python_comment_lines(fixture), 6)

    def test_shell_counts_every_line_with_hash_except_first_line_shebang(self):
        source = r'''#!/bin/zsh
echo "# quoted # repeated" "$#" "${name#pattern}"
cat <<'EOF'
# here-document data
EOF
# CHANGE-VERIFY: shell counts this too
#! only the first line is exempt
'''
        self.assertEqual(shell_comment_lines(source), 4)
        self.assertEqual(shell_comment_lines('echo "$#"\necho "${name#pattern}"'), 2)

    def test_tla_comments_exclude_strings_and_deduplicate_block_boundaries(self):
        source = r'''Value == "(* not a comment *) \\*" \* trailing
(* nested (* inner *) and
   another line
*) (* same line *) \* same line
\* CHANGE-VERIFY: directive
(* CHANGE-VERIFY: first line excluded
   second counted *)
'''
        self.assertEqual(tla_comment_lines(source), 5)


class CommentBudgetTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.golden = Path(directory.name) / 'comment-budget.golden'
        self.budgets = {'Model.tla': 3, 'Source.swift': 4}
        self.golden.write_text(json.dumps(self.budgets), encoding='utf-8')

    def reconcile(self, counts, *, update=False):
        return reconcile_budget(self.golden, counts, update=update)

    def test_unchanged_counts_and_decreases_in_tla_pass(self):
        self.assertEqual(self.reconcile({'Model.tla': 2, 'Source.swift': 4}), [])
        self.assertEqual(json.loads(self.golden.read_text()), self.budgets)

    def test_over_budget_and_new_file_report_actual_counts(self):
        diagnostics = self.reconcile({'Model.tla': 4, 'Source.swift': 5, 'New.py': 1})
        for path, count, budget in (('Model.tla', 4, 3), ('Source.swift', 5, 4), ('New.py', 1, 0)):
            with self.subTest(path=path):
                self.assertTrue(any(line.startswith(f'{path} has {count} comment lines, budget {budget}:')
                                    for line in diagnostics))

    def test_stale_budget_reports_update_and_can_be_lowered(self):
        counts = {'Model.tla': 2, 'Source.swift': 3}
        self.assertIn('lower the budget', self.reconcile(counts)[0])
        self.assertEqual(self.reconcile(counts, update=True), [])
        self.assertEqual(json.loads(self.golden.read_text()), counts)
        updated = self.golden.read_bytes()
        self.assertEqual(self.reconcile(counts, update=True), [])
        self.assertEqual(self.golden.read_bytes(), updated)
        self.assertEqual(self.reconcile(counts), [])

    def test_update_with_an_increase_rejects_the_entire_write(self):
        original = self.golden.read_bytes()
        diagnostics = self.reconcile({'Model.tla': 2, 'Source.swift': 5}, update=True)
        self.assertIn('Source.swift has 5 comment lines, budget 4', diagnostics[0])
        self.assertEqual(self.golden.read_bytes(), original)

    def test_update_removes_zero_rows(self):
        self.assertEqual(self.reconcile({'Source.swift': 0}, update=True), [])
        self.assertEqual(json.loads(self.golden.read_text()), {})
