#!/usr/bin/env python3
"""Copy a jar without its signature: drop META-INF/*.SF|RSA|DSA|EC and per-entry digests in the manifest."""
import sys, zipfile, re
src, dst = sys.argv[1], sys.argv[2]
zin = zipfile.ZipFile(src)
zout = zipfile.ZipFile(dst, 'w', zipfile.ZIP_DEFLATED)
for info in zin.infolist():
    n = info.filename
    if re.match(r'META-INF/[^/]+\.(SF|RSA|DSA|EC)$', n, re.I):
        continue
    data = zin.read(n)
    if n == 'META-INF/MANIFEST.MF':
        text = data.decode('utf-8').replace('\r\n', '\n')
        main = text.split('\n\n', 1)[0].rstrip('\n') + '\n\n'
        data = main.replace('\n', '\r\n').encode('utf-8')
    zi = zipfile.ZipInfo(n, date_time=info.date_time)
    zi.compress_type = info.compress_type
    zi.external_attr = info.external_attr
    zout.writestr(zi, data)
zout.close()
