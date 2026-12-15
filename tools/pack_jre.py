#!/usr/bin/env python3
"""Repack the openjdk21 JRE file pack (openjdk21-jre.json + .data.gz) for the browser.

usage: pack_jre.py SRC_DIR OUT_DIR [--modules FILE] [--drop PATH ...]

SRC_DIR has openjdk21-jre.json and the data file it names (from the emscripten-forge
openjdk21 package, share/openjdk21-wasm). --modules replaces lib/modules (a jlink'ed,
smaller module image); --drop removes files or directories (paths relative to the JRE root).
The output keeps the index format java_pre.js expects (root, dirs, files[p,o,s,m], links,
data, encoding, size, csize).
"""
import argparse, gzip, json, os, zlib

ap = argparse.ArgumentParser()
ap.add_argument('src'); ap.add_argument('out')
ap.add_argument('--modules'); ap.add_argument('--drop', nargs='*', default=[])
a = ap.parse_args()

idx = json.load(open(os.path.join(a.src, 'openjdk21-jre.json')))
raw = open(os.path.join(a.src, idx.get('data', 'openjdk21-jre.data.gz')), 'rb').read()
if idx.get('encoding') == 'gzip' or raw[:2] == b'\x1f\x8b':
    raw = gzip.decompress(raw)
assert len(raw) == idx['size'], 'size mismatch'

def dropped(p):
    return any(p == d or p.startswith(d.rstrip('/') + '/') for d in a.drop)

blob, files, off = bytearray(), [], 0
for f in idx['files']:
    if dropped(f['p']):
        continue
    data = raw[f['o']:f['o'] + f['s']]
    if a.modules and f['p'] == 'lib/modules':
        data = open(a.modules, 'rb').read()
    blob += data
    files.append({'p': f['p'], 'o': off, 's': len(data), 'm': f.get('m', 0o644)})
    off += len(data)

os.makedirs(a.out, exist_ok=True)
name = 'openjdk21-jre.data.gz'
comp = zlib.compressobj(9, zlib.DEFLATED, 31)          # gzip container
gz = comp.compress(bytes(blob)) + comp.flush()
open(os.path.join(a.out, name), 'wb').write(gz)
out = dict(idx)
out.update({'files': files, 'size': len(blob), 'csize': len(gz), 'data': name, 'encoding': 'gzip',
            'dirs': [d for d in idx['dirs'] if not dropped(d)],
            'links': [l for l in idx.get('links', []) if not dropped(l['p'])]})
json.dump(out, open(os.path.join(a.out, 'openjdk21-jre.json'), 'w'), separators=(',', ':'))
print(f'{len(files)} files, {len(blob)} bytes, {len(gz)} compressed')
