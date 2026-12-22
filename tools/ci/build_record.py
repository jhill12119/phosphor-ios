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
        if f.endswith(('-master.swiftdeps', '-primary.swiftdeps', 'build-record.yml', 'buildrecord.yml')) or (f.endswith('.swiftdeps') and 'Phosphor' in f and '+' not in f):
            p = os.path.join(root, f); found += 1
            st = os.stat(p)
            print(f'== {p}  ({st.st_size} bytes, modified {time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(st.st_mtime))} UTC)')
            if f.endswith('.priors'):
                continue
            text = open(p, errors='replace').read()
            print('\n'.join(text.split('\n')[:14]))
            for line in text.split('\n'):
                if name in line:
                    print('record:', line.strip()); break
print(f'{found} records')
for root, _, files in os.walk(dd):
    for f in files:
        if f.endswith('.priors'):
            print('priors:', os.path.join(root, f))
            # the folder's other files that are not one per source: where the record may be
            print('beside it:', ' '.join(sorted(x for x in os.listdir(root) if not x.startswith(('IslanderJS+',)) and not x.endswith(('.o', '.d', '.dia', '.swiftdeps', '.swiftconstvalues', '.bc')))[:60]))
# the output file map: its "" entry names the module's own outputs, the build record among them (swift-dependencies
# there is the record the driver reads to know what the last build saw); is each there?
import json
for root, _, files in os.walk(dd):
    for f in files:
        if f.endswith('-OutputFileMap.json'):
            m = json.load(open(os.path.join(root, f)))
            print('output file map:', os.path.join(root, f), len(m), 'entries')
            for k, v in m.get('', {}).items():
                print(f'  module {k}: {v}  exists={os.path.exists(v)}')
                if os.path.exists(v) and k == 'swift-dependencies':
                    print('   ', '\n    '.join(open(v, errors='replace').read().split('\n')[:10]))
            for k, v in m.items():
                if k.endswith(name):
                    print(f'  {name}:', {a: (b, os.path.exists(b)) for a, b in v.items()})
if os.path.exists(src):
    st = os.stat(src)
    print(f'{src} now: mtime {st.st_mtime:.0f} ({time.strftime("%Y-%m-%d %H:%M:%S", time.gmtime(st.st_mtime))} UTC)')
