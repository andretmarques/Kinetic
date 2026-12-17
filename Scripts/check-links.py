#!/usr/bin/env python3
# Usage: python3 Scripts/check-links.py
#
# Fails when a relative link in a tracked Markdown file names a path git does not track.
# Paths are compared as strings with exact case, because macOS file systems ignore case.
# shortcut: links inside code spans and fences are checked too; skip them if an example link ever needs to.
import posixpath
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

LINK = re.compile(r"""\]\(\s*([^)\s]+)|(?i:src|href)\s*=\s*["']([^"']*)""")
EXTERNAL = re.compile(r'^([a-z][a-z0-9+.-]*:|//)', re.I)


def broken_links(docs, tracked):
    known = set(tracked) | {str(folder) for path in tracked for folder in Path(path).parents}
    broken = []
    for doc, text in docs.items():
        for match in LINK.finditer(text):
            link = match.group(1) or match.group(2)
            target = unquote(re.split(r'[#?]', link)[0])
            if EXTERNAL.match(link):
                continue
            if posixpath.normpath(posixpath.join(posixpath.dirname(doc), target)) not in known:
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

if __name__ == '__main__':
    root = Path(__file__).resolve().parent.parent
    tracked = subprocess.run(['git', 'ls-files', '-z'], cwd=root, check=True, capture_output=True, text=True).stdout.split('\0')[:-1]
    docs = {path: (root / path).read_text(encoding='utf-8') for path in tracked if path.endswith('.md')}
    broken = broken_links(docs, tracked)
    print('\n'.join(broken) or f'{len(docs)} Markdown files: every relative link resolves')
    sys.exit(1 if broken else 0)
