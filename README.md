# ffdec-web — JPEXS Free Flash Decompiler in the browser

The complete desktop GUI of [JPEXS Free Flash Decompiler](https://github.com/jindrapetrik/jpexs-decompiler)
(FFDec 26.6.0, Java Swing), running unmodified in a web page on **OpenJDK 21 compiled to
WebAssembly** — the [emscripten-forge](https://emscripten-forge.org/usage/java.html) `openjdk21`
package, whose AWT draws windows through `x11.wasm`.

Everything runs client-side: SWF files are read from the user's disk into the page and nothing is
uploaded. Verified in Chrome: opening AS2 and AS3 SWFs, the tag tree, the animated Flash preview,
decompiling AS3 classes with syntax highlighting, *Export all parts* (fonts, frames, images, shapes,
sounds, texts, scripts…) through FFDec's own dialogs and folder chooser, downloading results as ZIP,
typing in dialogs, settings kept across reloads, and resizing. The rest of the GUI (editing, saving,
FLA/XML export, the other tools) is the same unmodified code but was not exercised one by one.

```
dist/                       static site, ~47 MB to download (cached after the first visit)
├── index.html              page: toolbar, loading screen, Files and Log panels
├── ffdec-web.js            loader + bridge (VM file system, commands, persistence, ZIP)
├── coi-serviceworker.js    adds COOP/COEP headers where the server does not
├── runtime/                OpenJDK 21 wasm runtime (relinked with fixes) + slim JRE pack
└── app/                    FFDec jars + launcher, packed and gzipped
```

## Why this toolchain

| Option | Verdict |
|---|---|
| **emscripten-forge openjdk21** (used) | A real HotSpot (Zero interpreter) + AWT/Swing via x11.wasm. Runs the stock `ffdec.jar` — the GUI is not rewritten, so "complete GUI" means the actual one. |
| TeaVM | AOT-compiles Java to JS/wasm, but has no AWT/Swing. FFDec's ~1,000 GUI classes (Swing, Substance L&F, Flamingo ribbon, jsyntaxpane) would have to be rewritten. |
| CheerpJ | Runs Swing jars, but it is a proprietary runtime loaded from a third-party CDN. |

## Quick start

```bash
./build.sh --serve        # builds dist/ and serves it on http://127.0.0.1:8000/
```

Requirements: Linux or macOS with `bash`, `curl`, `unzip`, `python3`. Everything else (micromamba,
emscripten 4.0.9, the wasm OpenJDK, a host JDK 21 for `javac`/`jlink`) is installed into `.build/`.
A full build takes ~2 minutes after downloads. `FFDEC_VERSION=… ./build.sh` packages another release.

### Deploy

`dist/` is a plain static site. It needs **HTTPS** (or `localhost`) and cross-origin isolation, because
Java threads are Web Workers sharing memory (`SharedArrayBuffer`):

* **Netlify / Cloudflare Pages**: the generated `_headers` file sets COOP/COEP. Upload `dist/`.
* **GitHub Pages / any static host**: works as is. `coi-serviceworker.js` adds the headers and reloads
  the page once on the first visit (`.nojekyll` is included).
* **nginx / Apache**: send `Cross-Origin-Opener-Policy: same-origin` and
  `Cross-Origin-Embedder-Policy: require-corp`.

It does not work from `file://`, and not inside sandboxed iframes without cross-origin isolation.

## Using it

* **Open file…** or drop files on the page. They are copied to `/home/web_user/files` in the VM and
  opened in FFDec (FFDec's own *Open* dialog sees the same folder).
* **Export / save** as usual: the folder choosers start in `/home/web_user/exports`. Open **Files**
  to download a file, or any folder as a ZIP.
* **Import / replace** (images, sounds, scripts…): **Files → Upload** puts files into the VM first.
* Settings (`~/.config/FFDec`) and opened files are kept in IndexedDB; **Files → Clear** removes them.

URL parameters: `?heap=1400m` (Java heap, default 1024m), `?lang=de` (UI language, default from the
browser), `?jvm=-Dfoo=bar,-Dbaz=1` (extra JVM options), `?debug` (mirror Java output to the console).

## How it works

### Launcher (`launcher/src/ffdecweb/WebMain.java`)
A 9 KB jar whose manifest `Class-Path` pulls in `ffdec.jar`; it calls the unmodified
`com.jpexs.decompiler.flash.gui.Main.main`. Before that it:

* **Injects the charset list.** `Utf8Helper.getAllowedCharsets()` encodes all 65,536 chars through
  each of ~170 charsets (~11 M calls) during GUI start-up. On an interpreter that was **~190 of 240 s**
  of start-up. The same algorithm runs at build time (`launcher/CharsetScan.java`) and the result is
  set by reflection, filtered by `Charset.isSupported`.
* Pre-creates an unstarted debugger server and turns off the update check (no sockets in the browser,
  both otherwise log errors).
* Points the open/export/save folders at `~/files` and `~/exports`.
* Reads commands from `System.in`, written by the page: `open <path>`, `fit <w> <h>` (keep the main
  window filling the viewport), `save` (write settings — FFDec only saves on exit, which a closed tab
  never reaches). Events go back on `System.out` as `@@ffdecweb …` lines.

### Start-up and size work
| Change | Effect |
|---|---|
| Charset list injected | GUI ready in **~28 s instead of ~4 min** (2-core sandbox, headless Chrome) |
| Jar signatures removed from `ffdec.jar`/`ffdec_lib.jar` | CLI start-up 7.2 s → 3.3 s (SHA-256 verifying every class in an interpreter) |
| `jlink` image with only the needed modules, no `ct.sym` | JRE download 58.5 MB → 22.9 MB |
| Jars stored uncompressed, whole app pack gzipped | App download 26.5 MB → 15.4 MB; no per-class inflating |

### Runtime fixes (`runtime/wasmfix.c`)
The runtime is relinked with `openjdk21-wasm-link --module` plus link-time wrappers
(`-Wl,--wrap=…`). These are bugs in the upstream packages, found here and worth reporting upstream:

1. **x11.wasm XImage leak.** Images returned by `XGetImage` and `XCreateImage` get a
   `destroy_image` hook that frees neither the pixel buffer nor the struct. Java2D creates and destroys
   one per blit/readback, so the animated Flash preview leaked ~40 MB/s and the VM aborted at the 2 GB
   wasm limit (`ckalloc → abort` in `XGetImage`). The wrapper installs a hook that frees both, per
   Xlib semantics.
2. **HarfBuzz callback signature mismatch.** `hb-jdk-font.cc` passes `static void _do_nothing(void)`
   to `hb_font_set_funcs` cast to `void (*)(void *)`. Native ABIs tolerate it; WebAssembly traps
   ("function signature mismatch") when `hb_font_destroy` calls it, killing the VM on the first
   complex text layout. The wrapper substitutes a correctly typed no-op for that one call.

The runtime is linked with `--profiling-funcs`, so any future crash shows function names.

### Java2D settings (`ffdec-web.js`)
`-Dsun.java2d.pmoffscreen=false -Dswing.volatileImageBufferEnabled=false` keep Swing's back buffer in
Java memory, and finished frames are copied to the canvas. With X11 pixmap back buffers, Java2D reads
pixels back for anti-aliased text and composites, and x11.wasm can return them before earlier drawing
has landed (empty text fields, black boxes behind labels). `-Dawt.useSystemAAFontSettings=on` gives
grayscale anti-aliasing. Default heap is 1 GB: the wasm memory is capped at 2 GB and the heap is
reserved up front, which leaves ~700 MB for native code, threads and images.

## Limitations

* **Speed**: HotSpot's Zero interpreter (no JIT in wasm). Start-up takes 15–60 s depending on the
  machine; decompiling large SWFs is several times slower than on the desktop.
* **Memory**: 2 GB wasm limit; use `?heap=` for very large files (up to ~1400m).
* **Not available**: everything needing the OS or network — Flash debugger, proxy, loading SWFs from
  process memory, update check, VLC video playback, Windows shell integration, sound output.
* Displays are rendered at 1× device pixels (x11.wasm), so text is softer on HiDPI screens.
* Keyboard input goes through x11.wasm; copy/paste with the system clipboard was not tested, and
  browser shortcuts (e.g. Ctrl+W) are still handled by the browser.

## Layout

```
build.sh                    full build (toolchain → dist/)
launcher/src/ffdecweb/      WebMain.java (launcher)
launcher/CharsetScan.java   precomputes FFDec's charset list
runtime/wasmfix.c           x11.wasm and HarfBuzz fixes, linked into the runtime
web/                        index.html, ffdec-web.js, coi-serviceworker.js
tools/                      strip_sig.py, store_jar.py, pack_app.py, pack_jre.py, licenses_index.py
```

## Licences

ffdec-web (launcher, page, scripts): GPL-3.0-or-later, like the FFDec GUI it extends.
FFDec: GPL-3.0 (GUI) / LGPL-3.0 (library) and the licences of its bundled libraries.
OpenJDK 21: GPL-2.0 with the Classpath exception. `runtime/wasmfix.c`: GPL-2.0 with the Classpath
exception. coi-serviceworker: MIT. DejaVu fonts: Bitstream Vera licence. `dist/licenses/` lists them all.
