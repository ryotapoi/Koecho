import os
from pathlib import Path
import re
import subprocess
import time

from surfaces import compare_golden


REFERENCE_ROOTS = ('Koecho/', 'Packages/', 'KoechoTests/', 'KoechoUITests/', 'scripts/',
                   'specs/', 'docs/', 'AGENTS.md', '.agents/', '.claude/')
GOLDEN = Path('scripts/testdata/adr-files.golden')
RETIRED = frozenset({
    '0001', '0003', '0004', '0005', '0009', '0010', '0011', '0012', '0013', '0016',
    '0017', '0018', '0019', '0020', '0021', '0023', '0024', '0025', '0029', '0032',
    '0035', '0036', '0038',
})
REFERENCE = re.compile(r'(?<![A-Za-z0-9_])(?:ADR[^\S\r\n]+|decisions/)(0[0-9]{3})(?![0-9])')


def reference_files(root):
    paths = subprocess.check_output(
        ['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard',
         '--', *REFERENCE_ROOTS], cwd=root)
    return sorted({os.fsdecode(path) for path in paths.split(b'\0') if path})


def reference_problems(root, paths):
    problems = []
    for name in paths:
        path = root / name
        if path.is_symlink() or not path.is_file():
            continue
        content = path.read_bytes()
        if b'\0' in content:
            continue
        for number, line in enumerate(content.decode('utf-8', errors='replace').splitlines(), 1):
            for match in REFERENCE.finditer(line):
                if match[1] in RETIRED:
                    problems.append({'location': f'{name}:{number}',
                                     'reference': match[0], 'fix': 'Remove the retired ADR reference.'})
    return problems


def check_decisions(golden, decisions, update):
    if not golden.is_file():
        return {'success': False, 'message': f'Missing golden: {golden.name}'}
    expected = set(golden.read_text(encoding='utf-8').splitlines()) - {''}
    added = sorted(decisions - expected)
    if added:
        return {'success': False, 'added': added, 'message': 'ADR files may only be removed.'}
    return compare_golden(golden, decisions, update and decisions < expected)


def check_adr_references(root):
    started = time.monotonic()
    result = {'success': False}
    try:
        decisions = {path.relative_to(root).as_posix() for path in (root / 'decisions').rglob('*')
                     if path.is_file() or path.is_symlink()}
        problems = reference_problems(root, reference_files(root))
        update = os.environ.get('KOECHO_UPDATE_GOLDEN') == '1' and not problems
        result['problems'] = problems
        result['golden'] = check_decisions(root / GOLDEN, decisions, update)
        result['success'] = not problems and result['golden']['success']
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        result['message'] = str(error)
    result['duration_seconds'] = round(time.monotonic() - started, 3)
    return result
