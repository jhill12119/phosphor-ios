#!/usr/bin/env python3
"""Give each file a modification time made from its content: the same text, the same time.

A fresh checkout (and a fresh translation) dates every file now, so an incremental build (swiftc -incremental,
Xcode) would compile everything again. Stamped by content, a file that did not change keeps the date the last
build saw and is skipped; one that changed gets another date and is compiled.

    python3 tools/ci/stamp_mtimes.py DIR_OR_FILE ...      (directories: every .swift, .h, .m, .c, .metal in them)
"""
import hashlib
import os
import sys

BASE = 978307200  # 2001-01-01, well in the past: never newer than a build's outputs
EXTS = ('.swift', '.h', '.m', '.c', '.metal')


def stamp(path):
    with open(path, 'rb') as f:
        h = hashlib.sha1(f.read()).digest()
    t = BASE + int.from_bytes(h[:4], 'big') % 400_000_000
    os.utime(path, (t, t))


def main(args):
    n = 0
    for a in args:
        if os.path.isdir(a):
            for root, _, files in os.walk(a):
                for name in files:
                    if name.endswith(EXTS):
                        stamp(os.path.join(root, name)); n += 1
        elif os.path.isfile(a):
            stamp(a); n += 1
    print(f'stamped {n} files by content')


if __name__ == '__main__':
    main(sys.argv[1:])
