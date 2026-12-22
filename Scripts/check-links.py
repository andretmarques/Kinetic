#!/usr/bin/env python3
# Usage: python3 Scripts/check-links.py
#
# Fails when a relative link in a tracked Markdown file names a path git does not track.
# Paths are compared as strings with exact case, because macOS file systems ignore case.
# Release notes are checked too, so moving a file that a shipped note links to means editing that note.
# shortcut: links inside code spans and fences are checked too; skip them if an example link ever needs to.
# shortcut: a reference definition whose target sits on the next line is skipped, and an unreadable or non-UTF-8 .md file stops the run with its path; reformat the definition if one ever appears.
# shortcut: srcset is not checked, and a relative name with a colon (Notes:v2.md) counts as a URL; write ./Notes:v2.md to have it checked.
import posixpath
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

# Group order matters: match.groups() yields the first non-empty group, and an empty <> or "" target is skipped because it would resolve to the file's folder.
TARGET = r'(?:<([^<>\n]*)>|((?:[^\s()<]|\([^\s()]*\))(?:[^\s()]|\([^\s()]*\))*))'
LINK = re.compile(rf"""\]\(\s*{TARGET}|^ {{0,3}}\[(?!\^)[^\]\n]+\]:[ \t]*{TARGET}|(?<![\w-])(?i:src|href)\s*=\s*["']([^"']*)""", re.M)
EXTERNAL = re.compile(r'^([a-z][a-z0-9+.-]*:|//)', re.I)


def broken_links(docs, tracked):
    known = set(tracked) | {str(folder) for path in tracked for folder in Path(path).parents}
    broken = []
    for doc, text in docs.items():
        for match in LINK.finditer(text):
            link = next((group for group in match.groups() if group), '').strip()
            target = unquote(re.split(r'[#?]', link)[0])
            if EXTERNAL.match(link):
                continue
            path = posixpath.normpath(posixpath.join(posixpath.dirname(doc), target))
            if path not in known or (target.endswith('/') and path in tracked):
                broken.append(f'{doc}: {link}')
    return broken


sample = ['README.md', 'Docs/guide.md', 'Docs/img/a.gif', 'Docs/My File.md', 'LICENSE']
assert broken_links({'README.md': '[g](Docs/guide.md#x) [d](Docs) [l](LICENSE "MIT") [s](Docs/My%20File.md) <img src="Docs/img/a.gif?raw=true">'}, sample) == []
assert broken_links({'README.md': '[w](https://x.y/z) [m](mailto:a@b.c) [h](//x.y) [t](#top) <a href="https://x.y">'}, sample) == []
assert broken_links({'Docs/guide.md': '[up](../README.md) [img](img/a.gif)'}, sample) == []
assert broken_links({'README.md': '[x](docs/guide.md) [y](Missing.md#a) <a href="Gone"> <img src=\'lost.png\'>'}, sample) == ['README.md: docs/guide.md', 'README.md: Missing.md#a', 'README.md: Gone', 'README.md: lost.png']
assert broken_links({'Docs/guide.md': '[out](../../README.md) [abs](/LICENSE) [img](a.gif)'}, sample) == ['Docs/guide.md: ../../README.md', 'Docs/guide.md: /LICENSE', 'Docs/guide.md: a.gif']
assert broken_links({'README.md': '[r](readme.md)'}, ['README.md']) == ['README.md: readme.md']
assert broken_links({'README.md': '<a href = "a"> <img SRC="b">'}, sample) == ['README.md: a', 'README.md: b']
assert broken_links({'README.md': '[w](HTTPS://x.y) [m](Mailto:a@b.c)'}, sample) == []
assert broken_links({'README.md': '[a]( nope.md)'}, sample) == ['README.md: nope.md']
assert broken_links({'README.md': '[a](<Docs/My File.md>) [b](<LICENSE>) [c](Foo_(1).md) `imageSrc = "x"` <i data-src="x"> <a href=" https://x.y">'}, sample + ['Foo_(1).md']) == []
assert broken_links({'README.md': '[r]: Missing.md\n[s]: <Gone.md> "t"\n[t]: LICENSE\n[a](<No File.md>) [b](No_(1).md)'}, sample) == ['README.md: Missing.md', 'README.md: Gone.md', 'README.md: No File.md', 'README.md: No_(1).md']
assert broken_links({'README.md': '[a](LICENSE/) [d](Docs/)'}, sample) == ['README.md: LICENSE/']
assert broken_links({'README.md': '[d](.)'}, []) == ['README.md: .']
assert broken_links({'README.md': '[^1]: See the spec'}, sample) == []
assert broken_links({'README.md': '[r]:\nSee the spec'}, sample) == []
# shortcut: prose that starts with [text]: word is read as a link definition, so a line like this one is reported; escape the bracket or reword if one ever appears.
assert broken_links({'README.md': '[Verify]: passes on main'}, sample) == ['README.md: passes']

if __name__ == '__main__':
    root = Path(__file__).resolve().parent.parent
    tracked = subprocess.run(['git', 'ls-files', '-z'], cwd=root, check=True, capture_output=True, text=True).stdout.split('\0')[:-1]
    docs = {}
    for path in tracked:
        if path.endswith('.md'):
            try:
                docs[path] = (root / path).read_text(encoding='utf-8')
            except (OSError, UnicodeDecodeError) as error:
                sys.exit(f'{path}: cannot read: {error}')
    broken = broken_links(docs, tracked)
    print('\n'.join(broken) or f'{len(docs)} Markdown files: every relative link resolves')
    sys.exit(1 if broken else 0)
