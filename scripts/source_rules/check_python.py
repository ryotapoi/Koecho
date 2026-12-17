import ast
import json
import os
from pathlib import Path
import subprocess
import sys


RULE_ID = 'SR4'
GUARD_ID = 'direct-ps'
FIXTURES = Path('scripts/testdata/source-rule-violations') / RULE_ID
HELPER = Path('scripts/process_listing.py')
PS_PATH = Path('/bin', 'ps').as_posix()


def violations(root, path):
    tree = ast.parse((root / path).read_bytes(), filename=str(path))
    if path == HELPER:
        tree.body = [statement for statement in tree.body
                     if not (isinstance(statement, ast.FunctionDef) and statement.name == 'ps_output')]
    return [
        f'{path}:{node.lineno}:{node.col_offset + 1}: {RULE_ID}/{GUARD_ID}: '
        f'Use process_listing.ps_output for {PS_PATH}'
        for node in ast.walk(tree)
        if isinstance(node, ast.Constant) and node.value == PS_PATH
    ]


def check_fixture(root):
    table = root / FIXTURES / 'conditions.json'
    rows = json.loads(table.read_text(encoding='utf-8'))
    if len(rows) != 1 or rows[0]['guardID'] != GUARD_ID:
        raise ValueError(f'{table}: expected one row for {RULE_ID}/{GUARD_ID}')
    path = FIXTURES / rows[0]['fixture']
    findings = violations(root, path)
    if len(findings) != 1:
        raise ValueError(f'{path}: expected one {RULE_ID}/{GUARD_ID} violation, detected {len(findings)}')
    print(f'Fixture detected: {findings[0]}', flush=True)


def python_sources(root):
    paths = subprocess.check_output(
        ['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard', '--', '*.py'],
        cwd=root,
    )
    candidates = {Path(os.fsdecode(path)) for path in paths.split(b'\0') if path}
    return sorted(path for path in candidates if (root / path).is_file())


def main(root):
    try:
        check_fixture(root)
        paths = python_sources(root)
        if not paths:
            raise ValueError(f'{RULE_ID}: no target matched repository Python sources')
        problems = [problem for path in paths for problem in violations(root, path)]
    except (OSError, SyntaxError, ValueError, subprocess.SubprocessError) as error:
        print(f'python-source-rules: {error}', file=sys.stderr)
        return 1
    if problems:
        print('\n'.join(problems), file=sys.stderr)
        return 1
    print(f'Python source rules passed ({RULE_ID}, {len(paths)} files).')
    return 0


if __name__ == '__main__':
    sys.exit(main(Path(sys.argv[1])))
