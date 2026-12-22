#!/usr/bin/env python3
"""Show the Swift driver's build record(s) under a DerivedData folder: where each is, its head (version, options
hash, build start time), and for one source the time the record holds next to the file's time now. Used by
build.yml to find out why an incremental build compiles every file.

    python3 tools/ci/build_record.py DERIVED_DATA SOURCE_FILE
"""
import os, re, sys, time

dd, src = sys.argv[1], sys.argv[2]
name = os.path.basename(src)
found = 0
for root, _, files in os.walk(dd):
    for f in files:
        if f.endswith('-master.swiftdeps') or f.endswith('.priors') and 'master' in f or f == 'build-record.yml':
            p = os.path.join(root, f); found += 1
            st = os.stat(p)
            print(f'== {p}  ({st.st_size} bytes, modified {time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(st.st_mtime))} UTC)')
            if f.endswith('.priors'):
                continue
            text = open(p, errors='replace').read()
            print('\n'.join(text.split('\n')[:8]))
            for line in text.split('\n'):
                if name in line:
                    print('record:', line.strip()); break
print(f'{found} records')
for root, _, files in os.walk(dd):
    for f in files:
        if f.endswith('.priors'):
            print('priors:', os.path.join(root, f))
if os.path.exists(src):
    st = os.stat(src)
    print(f'{src} now: mtime {st.st_mtime:.0f} ({time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(st.st_mtime))} UTC)')
