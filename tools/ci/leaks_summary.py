#!/usr/bin/env python3
"""Sum macOS leaks output (run with MallocStackLogging) by where each leak was made.

leaks prints each leaked block as a "Leak: 0x... size=N ..." line, then its "Call stack:" with the frames
separated by " | ", outermost first. Each block is put to the innermost frame of the game's translated code
(IslanderJS) on its stack, or failing that the innermost frame of the JS port (JS...). Prints the total and the
places holding the most bytes.
"""
import re, sys
from collections import defaultdict

text = open(sys.argv[1], errors="replace").read()
total = re.search(r"Process \d+: (\d+) leaks? for (\d+) total leaked bytes", text)
print("leaks:", total.group(0) if total else "no total line")
by = defaultdict(lambda: [0, 0])
blocks = re.split(r"\n(?=\s*(?:ROOT CYCLE: |ROOT LEAK: |)Leak: )", text)
for b in blocks:
    m = re.search(r"Leak: 0x[0-9a-f]+\s+size=(\d+)", b)
    if not m:
        continue
    size = int(m.group(1))
    st = re.search(r"Call stack: (.*)", b)
    where = "(no stack)"
    if st:
        frames = [f.strip() for f in st.group(1).split(" | ")]
        game = [f for f in frames if "IslanderJS" in f]
        port = [f for f in frames if re.search(r"\bJS[A-Z]|\bjs[A-Z]", f)]
        pick = (game or port or frames)[-1]
        where = re.sub(r"\s+\(in [^)]*\).*", "", pick)[:150]
    by[where][0] += 1
    by[where][1] += size
for where, (n, size) in sorted(by.items(), key=lambda kv: -kv[1][1])[:40]:
    print(f"leaks: {size / 1048576:8.1f} MB {n:8d} blocks  {where}")
