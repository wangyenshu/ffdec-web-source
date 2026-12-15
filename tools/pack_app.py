#!/usr/bin/env python3
"""Pack the FFDec application files into one data file + JSON index for ffdec-web.js.

usage: pack_app.py APPDIR OUTDIR [--gzip]

Writes OUTDIR/ffdec-app.json ({data, size, files:[{p,o,s}], encoding?, csize?}) and the data
file: ffdec-app.data, or with --gzip ffdec-app.data.gz (ffdec-web.js decompresses it with
DecompressionStream; a server that already strips the gzip encoding is fine too).
"""
import io, json, os, sys, zlib

args = [a for a in sys.argv[1:] if not a.startswith('--')]
src, out = args[0], args[1]
use_gzip = '--gzip' in sys.argv
os.makedirs(out, exist_ok=True)

data, files, off = io.BytesIO(), [], 0
for root, dirs, names in os.walk(src):
    dirs.sort()
    for n in sorted(names):
        full = os.path.join(root, n)
        rel = os.path.relpath(full, src).replace(os.sep, '/')
        b = open(full, 'rb').read()
        data.write(b)
        files.append({'p': rel, 'o': off, 's': len(b)})
        off += len(b)

raw = data.getvalue()
index = {'size': off, 'files': files}
if use_gzip:
    comp = zlib.compressobj(9, zlib.DEFLATED, 31)          # gzip container
    gz = comp.compress(raw) + comp.flush()
    open(os.path.join(out, 'ffdec-app.data.gz'), 'wb').write(gz)
    index.update({'data': 'ffdec-app.data.gz', 'encoding': 'gzip', 'csize': len(gz)})
else:
    open(os.path.join(out, 'ffdec-app.data'), 'wb').write(raw)
    index['data'] = 'ffdec-app.data'
json.dump(index, open(os.path.join(out, 'ffdec-app.json'), 'w'), separators=(',', ':'))
print(f'{len(files)} files, {off} bytes' + (f', {index["csize"]} compressed' if use_gzip else ''))
