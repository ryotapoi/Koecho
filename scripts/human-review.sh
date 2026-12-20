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
import tarfile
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


def swift_command(tool, directory):
    swift = Path(subprocess.check_output(['xcrun', '--find', tool], text=True).strip())
    host = swift.parent.parent / 'lib/swift/host'
    return [
        'xcrun', '--sdk', 'macosx', tool, '-module-cache-path', str(directory), '-I', str(host), '-L', str(host),
        '-Xlinker', '-rpath', '-Xlinker', str(host), '-lSwiftSyntax', '-lSwiftParser',
    ]


def swift_tests(sources):
    if not sources:
        return {}
    with tempfile.TemporaryDirectory(prefix='koecho-test-inventory-') as directory:
        command = swift_command('swift', directory) + ['scripts/swift_test_inventory.swift']
        output = subprocess.check_output(command, input=json.dumps(sources), encoding='utf-8')
    return json.loads(output)


def capture_swift_sources(revision, root):
    with subprocess.Popen(['git', 'archive', revision], stdout=subprocess.PIPE) as archive:
        with tarfile.open(fileobj=archive.stdout, mode='r|') as files:
            for entry in files:
                if entry.isfile() and entry.name.endswith('.swift'):
                    path = root / entry.name
                    path.parent.mkdir(parents=True, exist_ok=True)
                    path.write_bytes(files.extractfile(entry).read())
        if archive.wait() != 0:
            raise subprocess.CalledProcessError(archive.returncode, archive.args)


def swift_suppression_inventories():
    with tempfile.TemporaryDirectory(prefix='koecho-suppression-inventory-') as directory:
        root = Path(directory)
        binary = root / 'source-rules'
        sources = sorted(Path('scripts/source_rules').glob('*.swift'))
        subprocess.run(swift_command('swiftc', root) + [*sources, '-o', binary], check=True)
        inventories = {}
        for sign, revision in (('-', base), ('+', 'HEAD')):
            destination = root / sign
            capture_swift_sources(revision, destination)
            output = subprocess.check_output([binary, '--suppression-inventory', destination])
            inventories[sign] = json.loads(output)
        return inventories


def list_swift_suppression_counts(inventories):
    before = inventories['-']['counts']
    after = inventories['+']['counts']
    print('Swift concurrency suppressions (previous -> current, change)')
    for kind, count in sorted(after.items()):
        print(f'{kind}: {before[kind]} -> {count} ({count - before[kind]:+d})')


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


def list_changed_suppressions(swift_lines):
    suppression = re.compile(
        r'swiftlint:(?:disable|enable)'
        r'|shellcheck\s+disable|#\s*(?:noqa\b|type:\s*ignore\b)|unittest\.skip|@pytest\.mark\.(?:skip|xfail)'
        r'|\bskipTest\(|\bwithKnownIssue\(|@Test\s*\(\s*\.(?:disabled|enabled)|\bXCTSkip\w*\(')
    paths = ('*.swift', '*.py', '*.sh', ':(exclude)scripts/human-review.sh')
    names = diff(*paths, options=('--name-only', '-z')).split('\0')
    for name in filter(None, names):
        header = []
        positions = {}
        shown = False
        patch_text = diff(f':(literal){name}', options=('--unified=0',))
        for line in patch_text.split('\n'):
            if line.startswith('diff --git '):
                header = [line]
                positions = {}
                shown = False
            elif hunk := re.match(r'^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@', line):
                positions = {'-': int(hunk[1]), '+': int(hunk[2])}
            elif not positions and line.startswith(('--- ', '+++ ')):
                header.append(line)
            elif line[:1] in positions:
                sign = line[0]
                if positions[sign] in swift_lines[sign].get(name, ()) or suppression.search(line[1:]):
                    if not shown:
                        print(*header, sep='\n')
                        shown = True
                    print(line)
                positions[sign] += 1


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
inventories = swift_suppression_inventories()
list_swift_suppression_counts(inventories)
list_changed_suppressions({sign: inventory['lines'] for sign, inventory in inventories.items()})
print('\nXcode version and formal specifications (including faults)')
patch('.xcode-version', 'specs/')
PY
