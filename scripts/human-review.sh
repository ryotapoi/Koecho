#!/bin/sh
set -eu

if [ "$#" -ne 1 ]; then
    printf 'Usage: %s <previous tag>\n' "$0" >&2
    exit 2
fi
CDPATH= cd "$(dirname "$0")/.."
export GIT_OPTIONAL_LOCKS=0
if [ -n "$(git status --porcelain)" ]; then
    printf 'Commit or stash these changes first; the list covers only commits since %s:\n' "$1" >&2
    git status --short >&2
    exit 1
fi
tag=$(git show-ref --verify --hash "refs/tags/$1")
base=$(git rev-parse --verify "${tag}^{commit}")

exec python3 -B - "$base" <<'PY'
import ast
import json
from collections import Counter
from pathlib import Path
import re
import subprocess
import sys
import tempfile


base = sys.argv[1]


def git(*args):
    return subprocess.check_output(['git', '-c', 'core.quotePath=false', *args]).decode(
        'utf-8', errors='surrogateescape')


def diff(*paths, options=()):
    return git('diff', '--no-renames', '--no-ext-diff', '--no-textconv', '--no-color',
               *options, base, '--', *paths)


def changed_sources(paths):
    changed = diff(*paths, options=('--name-status', '-z')).strip('\0').split('\0')
    sources = {}
    for status, name in zip(changed[::2], changed[1::2]):
        path = Path(name)
        before = '' if status == 'A' else git('show', f'{base}:{name}')
        after = '' if status == 'D' else path.read_text(encoding='utf-8')
        sources[name] = (before, after)
    return sources


def inventory_changes(inventories):
    for name, versions in sorted(inventories.items()):
        before, after = map(Counter, versions)
        if before == after:
            continue
        print(name)
        for sign, entries in (('-', before - after), ('+', after - before)):
            for entry in sorted(entries.elements()):
                print(f'{sign} {entry}')


def swift_tests(sources):
    if not sources:
        return {}
    swift = Path(subprocess.check_output(['xcrun', '--find', 'swift'], text=True).strip())
    host = swift.parent.parent / 'lib/swift/host'
    with tempfile.TemporaryDirectory(prefix='koecho-test-inventory-') as directory:
        command = [
            str(swift), '-module-cache-path', directory, '-I', str(host), '-L', str(host),
            '-Xlinker', '-rpath', '-Xlinker', str(host), '-lSwiftSyntax', '-lSwiftParser',
            'scripts/swift_test_inventory.swift',
        ]
        output = subprocess.check_output(command, input=json.dumps(sources), encoding='utf-8')
    return json.loads(output)


def test_inventories():
    sources = changed_sources(
        ('KoechoTests/*.swift', 'KoechoUITests/*.swift', 'Packages/KoechoKit/Tests/*.swift', '*.py'))
    inventories = swift_tests({name: versions for name, versions in sources.items() if name.endswith('.swift')})
    for name, versions in sources.items():
        if name.endswith('.py'):
            inventories[name] = [
                re.findall(r'(?m)^\s*(?:async\s+)?def\s+(test_\w*)\s*\(', source)
                for source in versions
            ]
    return inventories


def verify_steps(path, source):
    names = []
    for node in ast.walk(ast.parse(source, filename=str(path))):
        if isinstance(node, ast.Dict):
            for key, value in zip(node.keys, node.values):
                if isinstance(key, ast.Constant) and key.value == 'step' and isinstance(value, ast.Constant):
                    names.append(value.value)
        if isinstance(node, ast.Assign) and any(
                isinstance(target, ast.Name) and target.id == 'CHECK_GATES' for target in node.targets):
            names.extend(ast.literal_eval(node.value))
    return names


def patch(*paths):
    text = diff(*paths, options=('--unified=0',))
    if text:
        print(text, end='')


print('Golden changes')
patch('scripts/testdata/*.golden', ':(exclude)*comment-budget.golden')
print('\nTest function changes')
inventory_changes(test_inventories())
print('\nVerification stage changes')
inventory_changes({
    name: [verify_steps(name, source) for source in versions]
    for name, versions in changed_sources(('scripts/verify.py',)).items()
})
print('\nRules and rule tables')
patch('scripts/source_rules/', 'scripts/testdata/source-rule-violations/', 'docs/enforced-rules.md',
      '.swiftlint.yml', '.swiftlint.yaml', '.claude/rules/')
print('\nComment budget and suppressions')
patch('*comment-budget.golden')
suppression = re.compile(
    r'@unchecked\s+Sendable|nonisolated\(unsafe\)|@preconcurrency|swiftlint:(?:disable|enable)'
    r'|shellcheck\s+disable|#\s*(?:noqa\b|type:\s*ignore\b)|unittest\.skip|@pytest\.mark\.(?:skip|xfail)'
    r'|\bskipTest\(|\bwithKnownIssue\(|@Test\s*\(\s*\.(?:disabled|enabled)|\bXCTSkip\w*\(')
header = []
showed = False
for line in diff('*.swift', '*.py', '*.sh', ':(exclude)scripts/human-review.sh',
                 options=('--unified=0',)).splitlines():
    if line.startswith('diff --git '):
        header = [line]
        showed = False
    elif line.startswith(('--- ', '+++ ')):
        header.append(line)
    elif line.startswith(('+', '-')) and suppression.search(line[1:]):
        if not showed:
            print(*header, sep='\n')
            showed = True
        print(line)
print('\nXcode version and formal specifications (including faults)')
patch('.xcode-version', 'specs/')
PY
