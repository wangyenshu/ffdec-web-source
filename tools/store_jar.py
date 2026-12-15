#!/usr/bin/env python3
"""Rewrite a jar with every entry STORED (uncompressed): the whole app pack is gzipped
for transfer, which compresses better across files, and the JVM skips inflating classes.
Native libraries for desktop platforms (.so/.dll/.dylib/.jnilib) are dropped: they cannot
load in WebAssembly."""
NATIVE = ('.so', '.dll', '.dylib', '.jnilib', '.a')
import sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(src) as zin, zipfile.ZipFile(dst, 'w', zipfile.ZIP_STORED) as zout:
    for info in zin.infolist():
        if info.filename.lower().endswith(NATIVE):
            continue
        zi = zipfile.ZipInfo(info.filename, date_time=info.date_time)
        zi.external_attr = info.external_attr
        zi.compress_type = zipfile.ZIP_STORED
        zout.writestr(zi, zin.read(info.filename))
