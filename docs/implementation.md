# Implementation notes

## Launcher

`ffdecweb.WebMain` calls FFDec's `Main.main` after it:

- sets `Utf8Helper.allowedCharsets` from a list computed at build time. FFDec computes the list by
  encoding every `char` with every charset, about 11 million calls, which take about 190 s in the
  interpreter;
- disables the update check and the debugger server, which need sockets;
- sets the default open and export folders and the UI language.

The page sends commands on standard input: `open <path>`, `fit <width> <height>`, `save` and
`selftest`. The launcher reports on standard output, in lines starting with `@@ffdecweb `: `ready`,
`opened`, `loaded` (from FFDec's after-load callback), `saved`, `selftest` and `error`.

`selftest` shapes text through HarfBuzz and draws 64 image blits and 64 translucent anti-aliased
fills on the main window. Those are the code paths of the two runtime fixes below. The smoke test
compares `wasmfix_heap_in_use()`, which `runtime/wasmfix.c` exports as `mallinfo().uordblks`,
before and after the self-test. With the fixes it grows by about 0.3 MB; without the image fix it
grows by about 100 MB.

## Size and start-up

- Jar signatures are removed, because verifying every loaded class is slow in the interpreter.
- The JDK image is rebuilt with `jlink`, keeping only the needed modules and dropping `lib/ct.sym`
  (58.5 MB to 22.9 MB).
- Jars are stored uncompressed and the application pack is gzipped (26.5 MB to 15.4 MB).

## Runtime fixes (`runtime/wasmfix.c`)

- **x11.wasm image leak.** The destroy hook of images from `XGetImage` and `XCreateImage` frees
  nothing. Java2D creates one image per blit, so the SWF preview leaked about 40 MB/s until the
  2 GB limit. Wrappers install a hook that frees the image.
- **HarfBuzz callback type.** OpenJDK's `hb-jdk-font.cc` passes `void _do_nothing(void)` as a
  `void (*)(void *)` destroy callback. WebAssembly traps on that call. A wrapper replaces it with a
  correctly typed no-op.

## JVM options

- `-Dsun.java2d.pmoffscreen=false` and `-Dswing.volatileImageBufferEnabled=false` keep Swing's back
  buffer in Java memory. With X11 pixmap buffers, text fields rendered empty.
- `-Dawt.useSystemAAFontSettings=on` turns on grayscale text anti-aliasing.
- `-Xmx1024m` sets the heap. It is reserved at start, and the rest of the 2 GB is needed for
  native allocations.

## Open issues

- Indirect calls through cast function pointers have not been fully audited. One case (HarfBuzz)
  was found and fixed, and the linker reports no signature mismatches between object files.
- JNI native signatures have not been checked against their Java declarations.
- Rendering is one canvas pixel per CSS pixel, so text is soft on HiDPI screens.
- Clipboard copy and paste has not been tested.
