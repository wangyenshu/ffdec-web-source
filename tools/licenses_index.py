#!/usr/bin/env python3
"""Write licenses/index.html listing the licence files of everything shipped in dist/."""
import html, os, sys
d = sys.argv[1]
rows = []
for root, dirs, files in os.walk(d):
    dirs.sort()
    for f in sorted(files):
        if f == 'index.html':
            continue
        rel = os.path.relpath(os.path.join(root, f), d).replace(os.sep, '/')
        rows.append(f'<li><a href="{html.escape(rel)}">{html.escape(rel)}</a></li>')
open(os.path.join(d, 'index.html'), 'w').write(f"""<!doctype html><meta charset="utf-8"><title>Licences</title>
<style>body{{font:14px/1.5 system-ui,sans-serif;max-width:860px;margin:2em auto;padding:0 1em}}</style>
<h1>Licences</h1>
<p><b>JPEXS Free Flash Decompiler</b> (GUI: GPL-3.0-or-later, library: LGPL-3.0-or-later) and the
libraries it bundles; <b>OpenJDK 21</b> (GPL-2.0 with the Classpath exception) built for WebAssembly by
emscripten-forge with x11.wasm; DejaVu fonts; and the ffdec-web launcher and page (GPL-3.0-or-later).
Source: <a href="https://github.com/jindrapetrik/jpexs-decompiler">FFDec</a>,
<a href="https://github.com/emscripten-forge/recipes">emscripten-forge recipes</a>,
<a href="https://github.com/openjdk/jdk21u">OpenJDK 21u</a>.</p>
<ul>{''.join(rows)}</ul>
""")
