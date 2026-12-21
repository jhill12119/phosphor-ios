#!/usr/bin/env python3
"""Compile Swift files into an executable incrementally, keeping the build in a directory between runs.

    python3 tools/ci/swift_incremental.py BUILD_DIR OUTPUT -- SWIFTC_FLAGS... -- FILES...

The objects and dependency records go in BUILD_DIR (one per input, named by its path); swiftc compiles only the
inputs whose date changed (stamp them by content first: tools/ci/stamp_mtimes.py) and those that depend on what
changed. Prints how many inputs were compiled. The compiler's output goes to stdout as usual.
"""
import json
import os
import re
import subprocess
import sys


def main(argv):
    build, out = argv[0], argv[1]
    rest = argv[3:]
    i = rest.index('--')
    flags, files = rest[:i], sorted(rest[i + 1:])
    os.makedirs(build, exist_ok=True)
    ofm = {'': {'swift-dependencies': os.path.join(build, 'main.swiftdeps')}}
    for f in files:
        key = re.sub(r'[^A-Za-z0-9_.+-]', '_', f)
        ofm[f] = {'object': os.path.join(build, key + '.o'), 'swift-dependencies': os.path.join(build, key + '.swiftdeps')}
    with open(os.path.join(build, 'ofm.json'), 'w') as fh:
        json.dump(ofm, fh, indent=1)
    cmd = ['swiftc', '-incremental', '-driver-show-incremental', '-output-file-map', os.path.join(build, 'ofm.json'),
           *flags, '-o', out, *files]
    # which inputs were compiled: those whose object file is new or newer after the build
    def obj_times():
        t = {}
        for f in files:
            try:
                t[f] = os.stat(ofm[f]['object']).st_mtime_ns
            except OSError:
                t[f] = None
        return t
    before = obj_times()
    p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    text = p.stdout
    after = obj_times()
    compiled = {os.path.basename(f) for f in files if after[f] is not None and after[f] != before[f]}
    shown = [l for l in text.splitlines() if not l.startswith(('Incremental compilation:', 'remark: Incremental', 'remark: Found', 'remark: Queuing', 'remark: Skipping', 'remark: Starting', 'remark: Finished', 'remark: Scheduling', 'remark: Enabling', 'remark: Fingerprint', 'remark: Following'))]
    print('\n'.join(shown))
    print(f'incremental: {len(compiled)} of {len(files)} inputs compiled')
    for name in sorted(compiled):
        print(f'  compiled {name}')
    return p.returncode


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
