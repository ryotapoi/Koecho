import ast
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
import tokenize


GOLDEN = Path('scripts/testdata/comment-budget.golden')
EXTENSIONS = {'.swift', '.py', '.sh', '.tla'}


def is_verification_directive(payload):
    return payload.lstrip().startswith('CHANGE-VERIFY:')


def python_comment_lines(path):
    with tokenize.open(path) as stream:
        source = stream.read()
    lines = {token.start[0] for token in tokenize.generate_tokens(io.StringIO(source).readline)
             if token.type == tokenize.COMMENT
             and not (token.start == (1, 0) and token.string.startswith('#!'))
             and not is_verification_directive(token.string[1:])}
    docstring_owners = (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)
    for node in ast.walk(ast.parse(source, filename=str(path))):
        if isinstance(node, docstring_owners) and ast.get_docstring(node, clean=False) is not None:
            docstring = node.body[0].value
            lines.update(range(docstring.lineno, docstring.end_lineno + 1))
    return len(lines)


TLA_TOKEN = re.compile(r'\(\*|\*\)|\\\*|"|\n')
TLA_STRING = re.compile(r'(?:[^"\\\n]|\\.)*"')


def tla_comment_lines(source):
    lines = set()
    index = 0
    line = 1
    depth = 0
    while match := TLA_TOKEN.search(source, index):
        index = match.end()
        token = match.group()
        if token == '\n':
            line += 1
            if depth:
                lines.add(line)
        elif token == '(*':
            depth += 1
            if not is_verification_directive(source[index:].partition('\n')[0]):
                lines.add(line)
        elif token == '*)' and depth:
            depth -= 1
        elif not depth and token == '"':
            string = TLA_STRING.match(source, index)
            if string:
                index = string.end()
        elif not depth and token == r'\*':
            end = source.find('\n', index)
            if end == -1:
                end = len(source)
            if not is_verification_directive(source[index:end]):
                lines.add(line)
            index = end
    return len(lines)


def shell_comment_lines(source):
    return sum('#' in line for number, line in enumerate(source.split('\n'), 1)
               if not (number == 1 and line.startswith('#!')))


def comment_counts(root, swift_runner, timeout):
    tracked = subprocess.check_output(['git', 'ls-files', '-z'], cwd=root, timeout=timeout)
    paths = sorted({Path(os.fsdecode(name)) for name in tracked.split(b'\0') if name})
    paths = [path for path in paths if path.suffix in EXTENSIONS and (root / path).exists()]
    swift = [str(path) for path in paths if path.suffix == '.swift']
    completed = subprocess.run([str(swift_runner), '--comment-lines', str(root)],
                               input=json.dumps(swift), text=True, capture_output=True, timeout=timeout)
    if completed.returncode:
        raise ValueError(completed.stderr.strip())
    swift_counts = json.loads(completed.stdout)
    if len(swift_counts) != len(swift):
        raise ValueError('SwiftSyntax did not return a comment count for every Swift path')
    counts = dict(zip(swift, swift_counts))
    for path in paths:
        if path.suffix == '.py':
            counts[str(path)] = python_comment_lines(root / path)
        elif path.suffix == '.sh':
            counts[str(path)] = shell_comment_lines((root / path).read_text(encoding='utf-8'))
        elif path.suffix == '.tla':
            counts[str(path)] = tla_comment_lines((root / path).read_text(encoding='utf-8'))
    return counts


def reconcile_budget(golden, counts, *, update):
    budgets = json.loads(golden.read_text(encoding='utf-8'))
    if not isinstance(budgets, dict) or any(
            Path(path).suffix not in EXTENSIONS or type(budget) is not int or budget <= 0
            for path, budget in budgets.items()):
        raise ValueError(f'{golden}: expected a map of source paths to positive comment budgets')
    problems = []
    lowered = {}
    for path in sorted(counts.keys() | budgets.keys()):
        budget = budgets.get(path, 0)
        count = counts.get(path, 0)
        if count > budget:
            problems.append(
                f'{path} has {count} comment lines, budget {budget}: Koecho is removing code comments. '
                "Express the reason as a name, a type, or a check's failure message; "
                'put history in the commit body')
        elif count < budget and not update and Path(path).suffix != '.tla':
            problems.append(
                f'{path} has {count} comment lines, budget {budget}: '
                'lower the budget with scripts/verify.py comment-budget --update')
        if count and count <= budget:
            lowered[path] = count
    if update and not problems and lowered != budgets:
        with tempfile.TemporaryDirectory(dir=golden.parent) as directory:
            updated = Path(directory) / golden.name
            updated.write_text(json.dumps(lowered, indent=2, sort_keys=True) + '\n', encoding='utf-8')
            updated.replace(golden)
    return problems


def comment_budget(root, swift_runner, timeout, *, update=False):
    started = time.monotonic()
    result = {'success': False}
    try:
        counts = comment_counts(root, swift_runner, timeout)
        problems = reconcile_budget(root / GOLDEN, counts, update=update)
        result.update(success=not problems, problems=problems, files_checked=len(counts))
    except (OSError, ValueError, SyntaxError, subprocess.SubprocessError, tokenize.TokenError) as error:
        result['message'] = str(error)
    result['duration_seconds'] = round(time.monotonic() - started, 3)
    return result
