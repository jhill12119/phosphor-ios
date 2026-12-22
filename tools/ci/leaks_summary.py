#!/usr/bin/env python3
"""Sum macOS leaks output (leaks run with MallocStackLogging) by where the leaked objects were made.

leaks groups the leaked objects by allocation stack: "STACK OF n INSTANCES OF 'ROOT CYCLE: <JSObject>':", the stack
(innermost frame numbered 0), "====", then "    51571 (150M) << TOTAL >>". Each group is put to the innermost frame of
the game's translated code (IslanderJS) on its stack and the next game frame out (who called it). Prints the total
and the groups holding the most.
"""
import re, sys

text = open(sys.argv[1], errors="replace").read()
total = re.search(r"Process \d+: (\d+) leaks? for (\d+) total leaked bytes", text)
print("leaks:", total.group(0) if total else "no total line")
UNIT = {"K": 1 / 1024, "M": 1, "G": 1024}
rows = []
for m in re.finditer(r"STACK OF (\d+) INSTANCES OF '([^']*)':\n(.*?)\n====\n\s*(\d+) \(([\d.]+)([KMG]?)\) << TOTAL >>", text, re.S):
    n, kind, stack, _, size, unit = m.groups()
    mb = float(size) * UNIT.get(unit, 1 / 1048576)
    frames = []
    for line in stack.split("\n"):
        f = re.match(r"\s*(\d+)\s+\S+\s+0x[0-9a-f]+\s+(.*?)\s+\+\s+\d+\s*$", line)
        if f:
            frames.append((int(f.group(1)), f.group(2)))
    frames.sort()
    game = [name for _, name in frames if "IslanderJS" in name]
    def short(s):
        s = re.sub(r"partial apply for ", "", s)
        return s[:110]
    where = short(game[0]) if game else "(no game frame)"
    caller = next((short(g) for g in game[1:] if "closure" not in g.split(" in ")[0] or g != game[0]), "")
    rows.append((mb, int(n), kind, where, caller))
rows.sort(key=lambda r: -r[0])
for mb, n, kind, where, caller in rows[:30]:
    print(f"leaks: {mb:8.1f} MB {n:7d} x {kind[:28]:28s} {where}  <- {caller}")
