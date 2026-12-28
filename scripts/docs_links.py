from collections import Counter
import html
import os
from pathlib import Path
import re
import subprocess
import time
import unicodedata
from urllib.parse import unquote


HEADING = re.compile(r'^ {0,3}(#{1,6})(?:[ \t]+|$)(.*)$')
SETEXT = re.compile(r'^ {0,3}(=+|-+)[ \t]*$')
FENCE = re.compile(r'^ {0,3}(`{3,}|~{3,})(.*)$')
LIST_ITEM = re.compile(r'^ {0,3}(?:[-+*]|[0-9]{1,9}[.)])(?: {1,4}(?=\S)| |$)')
THEMATIC_BREAK = re.compile(r'^ {0,3}([-*])(?: *\1){2,} *$')
CODE_SPAN = re.compile(r'(?<!`)(`+)(?!`).*?(?<!`)\1(?!`)', re.DOTALL)
LINK = re.compile(
    r'(?<!\\)\[([^\[\]\n]*)\]\([ \t]*(<[^<>\n]*>|(?:\\.|[^\s()\\]|\([^()\n]*\))+)'
    r'''(?:[ \t]+(?:"[^"\n]*"|'[^'\n]*'|\([^()\n]*\)))?[ \t]*\)'''
)
LINK_DEFINITION = re.compile(r'^ {0,3}\[[^\]\n]+\]:[ \t]*(<[^<>\n]+>|\S+)')


def markdown_lines(text):
    text = re.sub(r'<!--.*?-->', lambda match: '\n' * match[0].count('\n'), text, flags=re.DOTALL)
    fence = None
    list_indents = [0]
    for original in text.splitlines():
        line = original.expandtabs(4)
        if not line.strip():
            yield ''
            continue

        indent = len(line) - len(line.lstrip(' '))
        while indent < list_indents[-1]:
            list_indents.pop()
            fence = None

        line = line[list_indents[-1]:]
        if fence is None:
            while not THEMATIC_BREAK.fullmatch(line) and (item := LIST_ITEM.match(line)):
                list_indents.append(list_indents[-1] + item.end())
                line = line[item.end():]

        delimiter = FENCE.match(line)
        if fence is not None:
            if (delimiter and delimiter[1].startswith(fence) and not delimiter[2].strip()):
                fence = None
            yield ''
        elif delimiter:
            fence = delimiter[1]
            yield ''
        elif line.startswith('    '):
            yield ''
        else:
            yield line


def headings(lines):
    for index, line in enumerate(lines):
        heading = HEADING.match(line)
        if heading:
            yield re.sub(r'(?:^|[ \t]+)#+[ \t]*$', '', heading[2]).strip()
        elif index and SETEXT.fullmatch(line):
            title = lines[index - 1].strip()
            if title and not (HEADING.match(title) or SETEXT.fullmatch(title)):
                yield title


def anchors(lines):
    used = set()
    duplicates = Counter()
    for title in headings(lines):
        title = LINK.sub(r'\1', title)
        title = html.unescape(re.sub(r'<[^>]+>', '', title)).lower()
        base = ''.join('-' if character == ' ' else character for character in title
                       if character in ' -_' or unicodedata.category(character)[0] in 'LMN')
        anchor = base
        while anchor in used:
            duplicates[base] += 1
            anchor = f'{base}-{duplicates[base]}'
        used.add(anchor)
    return used


def markdown_problems(root, documents):
    known_anchors = {}
    problems = []
    for path, lines in documents.items():
        prose = CODE_SPAN.sub(lambda match: re.sub(r'[^\n]', 'x', match[0]), '\n'.join(lines))
        for number, line in enumerate(prose.splitlines(), 1):
            destinations = [match[2] for match in LINK.finditer(line)]
            definition = LINK_DEFINITION.match(line)
            if definition:
                destinations.append(definition[1])
            for destination in destinations:
                destination = destination.removeprefix('<').removesuffix('>')
                if re.match(r'^(?:/|[a-zA-Z][a-zA-Z0-9+.-]*:)', destination):
                    continue
                target_path, _, fragment = destination.partition('#')
                target_path = unquote(target_path.partition('?')[0])
                target = (root / path.parent / target_path if target_path else root / path).resolve()
                if not target.exists():
                    problems.append({'location': f'{path}:{number}', 'rule': 'relative-path',
                                     'message': f'Missing link target: {destination}'})
                elif fragment and target.is_file() and target.suffix.lower() == '.md':
                    if target not in known_anchors:
                        relative = Path(os.path.relpath(target, root))
                        target_lines = documents.get(relative)
                        if target_lines is None:
                            target_lines = list(markdown_lines(target.read_text(encoding='utf-8')))
                        known_anchors[target] = anchors(target_lines)
                    if unquote(fragment) not in known_anchors[target]:
                        problems.append({'location': f'{path}:{number}', 'rule': 'markdown-heading',
                                         'message': f'Missing heading: {destination}'})
    return problems


def check_docs_links(root, timeout):
    started = time.monotonic()
    root = root.resolve()
    problems = []
    try:
        tracked = subprocess.check_output(['git', 'ls-files', '-z', '--', ':(icase,glob)**/*.md'],
                                          cwd=root, timeout=timeout)
        documents = {}
        for entry in tracked.split(b'\0'):
            if entry:
                path = Path(os.fsdecode(entry))
                if not os.path.lexists(root / path):
                    continue
                try:
                    documents[path] = list(markdown_lines((root / path).read_text(encoding='utf-8')))
                except (OSError, UnicodeError) as error:
                    problems.append({'location': str(path), 'rule': 'read-markdown', 'message': str(error)})
        problems.extend(markdown_problems(root, documents))
    except (OSError, UnicodeError, subprocess.SubprocessError) as error:
        problems.append({'location': '.', 'rule': 'docs-input', 'message': str(error)})
    return {'success': not problems, 'problems': problems,
            'duration_seconds': round(time.monotonic() - started, 3)}
