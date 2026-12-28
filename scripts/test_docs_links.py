from pathlib import Path
import subprocess
import tempfile
import unittest

from docs_links import check_docs_links


class DocsLinksTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.git('init', '-q')
        self.write('README.md', '[案内](docs/guide.md)\n')
        self.write('docs/guide.md', '# 日本語 & Swift/API!\n')
        self.write('docs/Example.swift', '')
        self.git('add', '.')

    def git(self, *arguments):
        return subprocess.check_output(
            ['git', *arguments], cwd=self.root, text=True).strip()

    def write(self, path, content):
        file = self.root / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(content, encoding='utf-8')

    def assert_problem(self, rule, location):
        result = check_docs_links(self.root, 10)
        self.assertFalse(result['success'])
        self.assertEqual([(item['rule'], item['location']) for item in result['problems']],
                         [(rule, location)])

    def test_relative_path_uses_tracked_markdown_in_the_working_tree(self):
        self.write('docs/untracked.md', '[untracked](missing.md)\n')
        self.write('docs/guide.md', '# Guide\n[origin](README.md)\n')
        self.assert_problem('relative-path', 'docs/guide.md:2')
        self.write('docs/guide.md', '# Guide\n[origin](../README.md)\n')
        self.assertTrue(check_docs_links(self.root, 10)['success'])

    def test_unstaged_deletion_is_skipped_but_links_to_it_are_reported(self):
        (self.root / 'docs/guide.md').unlink()
        self.assert_problem('relative-path', 'README.md:1')
        self.write('README.md', '')
        self.assertTrue(check_docs_links(self.root, 10)['success'])

    def test_markdown_heading_must_exist_in_destination(self):
        self.write('README.md', '[guide](docs/guide.md#日本語--swift-api)\n')
        self.assert_problem('markdown-heading', 'README.md:1')
        self.write('README.md', '[guide](docs/guide.md#日本語--swiftapi)\n')
        self.assertTrue(check_docs_links(self.root, 10)['success'])

    def test_nested_list_paragraph_is_checked_but_indented_code_is_ignored(self):
        self.write('README.md', '''- Entry
  - Details

    [guide](missing.md)

        [code](also-missing.md)
''')
        self.assert_problem('relative-path', 'README.md:4')

    def test_valid_fragments_and_examples(self):
        self.write('docs/guide.md', '''# 日本語 & Swift/API!

## `Code` and punctuation?
## `Code` and punctuation?

Setext title
------------

[same file](#%E6%97%A5%E6%9C%AC%E8%AA%9E--swiftapi)
[duplicate](#code-and-punctuation-1)
[setext](#setext-title)
[`other file`](../README.md)
[directory](.)
[source](Example.swift#L9-L11)
[external](https://example.test/missing#anything)
`[inline code](missing.md)`

```markdown
[code block](missing.md)
## Invisible heading
```

~~~
[another code block](missing.md)
~~~

    [indented code](missing.md)
''')
        self.assertTrue(check_docs_links(self.root, 10)['success'])
        self.write('README.md', '[guide](docs/guide.md#invisible-heading)\n')
        self.assert_problem('markdown-heading', 'README.md:1')
