# ffdec-web

The [JPEXS Free Flash Decompiler](https://github.com/jindrapetrik/jpexs-decompiler) (FFDec) desktop
GUI running in the browser on OpenJDK 21 compiled to WebAssembly
([emscripten-forge](https://emscripten-forge.org/usage/java.html) `openjdk21`). FFDec is used
unmodified. This repository contains the build script, a launcher, the web page and fixes for the
runtime.

## Build

Requires Linux or macOS with `bash`, `curl`, `unzip` and `python3`. The toolchain is installed into
`.build/`.

```bash
./build.sh            # output in dist/
./build.sh --serve    # also serve dist/ on http://127.0.0.1:8000/
```

`FFDEC_VERSION` selects the FFDec release (default 26.6.0). `JAVA_HOME` must point to a JDK 21; one
is installed if it does not. Other variables are listed at the top of `build.sh`.

## Deploy

The site must be served over HTTPS or from `localhost`, with cross-origin isolation. GitHub Pages
works through `coi-serviceworker.js`; Netlify and Cloudflare Pages use the generated `_headers`.
Other servers must send `Cross-Origin-Opener-Policy: same-origin` and
`Cross-Origin-Embedder-Policy: require-corp`.

`.github/workflows/pages.yml` builds and tests every push and pull request, and deploys `dist/` from
`main` to the `gh-pages` branch, creating the branch if needed. To publish it, set
*Settings → Pages → Deploy from a branch* to `gh-pages`, `/ (root)`.

## Test

```bash
pip install playwright && python3 -m playwright install chromium
python3 tools/serve.py dist 8000 &
python3 tools/smoke_test.py http://127.0.0.1:8000/
```

The test starts FFDec, runs the launcher's self-test (text shaping, 128 draws on the window) and
fails if the VM stops or if `malloc` usage grows by more than 32 MB. It then opens a generated SWF
and waits until FFDec has loaded it. It checks counted work, not elapsed time.

## Limitations

- The JVM is interpreted: start-up takes 15–60 s, and decompiling is slower than on the desktop.
- Memory is limited to 2 GB. The Java heap defaults to 1 GB; `?heap=1400m` changes it.
- Not available: Flash debugger, proxy, memory search, VLC video, sound.
- Tested in Chrome only.

Other URL parameters: `?lang=de`, `?jvm=-Dkey=value,...`, `?debug` (Java output in the console).

Implementation details: [docs/implementation.md](docs/implementation.md).

## Licence

GPL-3.0-or-later. `runtime/wasmfix.c` is GPL-2.0 with the Classpath exception. The licences of FFDec,
OpenJDK and the bundled libraries are copied to `dist/licenses/`.
