#!/usr/bin/env bash
# build.sh -- build the browser version of JPEXS Free Flash Decompiler (FFDec).
#
#   ./build.sh                 build dist/ (static site) from the official FFDec release
#   ./build.sh --serve         ... then serve dist/ on http://127.0.0.1:8000/
#
# Environment (all optional):
#   FFDEC_VERSION   FFDec release to package            (default 26.6.0)
#   WORK            scratch directory                   (default ./.build)
#   OUT             output directory                    (default ./dist)
#   JAVA_HOME       a JDK 21+ used for javac/jlink      (default: installed from conda-forge)
#   MAMBA           a micromamba binary                 (default: downloaded)
#
# What it does
#   1. Installs the toolchain with micromamba: emscripten-forge `openjdk21` (OpenJDK 21 Zero VM
#      + AWT/X11 for emscripten-wasm32, with x11.wasm) and `openjdk-tools` (emcc 4.0.9 and
#      openjdk21-wasm-link), plus a host JDK 21 if JAVA_HOME is not set.
#   2. Downloads the FFDec release zip from GitHub.
#   3. Prepares the jars for an interpreter-only JVM: removes the jar signatures (verifying
#      them costs ~40% of start-up) and stores entries uncompressed (gzip of the whole pack
#      is smaller, and classes need no inflating).
#   4. Builds the launcher (ffdec-web.jar, see launcher/src) and its precomputed charset list.
#   5. Relinks the WebAssembly runtime with runtime/wasmfix.c: fixes an x11.wasm XGetImage
#      leak (memory ran out while the Flash preview runs) and a HarfBuzz callback whose
#      signature mismatch traps in WebAssembly (crashed on text layout).
#   6. Makes a smaller module image with jlink (only the modules FFDec needs) and repacks the
#      JRE file pack without ct.sym: 58 MB -> ~23 MB download.
#   7. Packs the app and assembles dist/.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
FFDEC_VERSION="${FFDEC_VERSION:-26.6.0}"
WORK="${WORK:-$HERE/.build}"
OUT="${OUT:-$HERE/dist}"
EF_CHANNEL="https://repo.prefix.dev/emscripten-forge-4x"
SERVE=0
[ "${1:-}" = "--serve" ] && SERVE=1

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
mkdir -p "$WORK"
WORK="$(cd "$WORK" && pwd)"
unset _JAVA_OPTIONS || true

# ---------------------------------------------------------------- 1. toolchain
export MAMBA_ROOT_PREFIX="$WORK/mamba"
if [ -z "${MAMBA:-}" ]; then
  MAMBA="$WORK/micromamba/bin/micromamba"
  if [ ! -x "$MAMBA" ]; then
    say "Downloading micromamba"
    mkdir -p "$WORK/micromamba"
    case "$(uname -s)-$(uname -m)" in
      Linux-x86_64) plat=linux-64 ;; Linux-aarch64) plat=linux-aarch64 ;;
      Darwin-arm64) plat=osx-arm64 ;; Darwin-x86_64) plat=osx-64 ;;
      *) echo "unsupported build host $(uname -sm)" >&2; exit 1 ;;
    esac
    curl -fsSL "https://micro.mamba.pm/api/micromamba/$plat/latest" | tar -xj -C "$WORK/micromamba" bin/micromamba
  fi
fi
TOOLS="$WORK/env-tools"
JVM="$WORK/env-jvm"
if [ ! -x "$TOOLS/bin/openjdk21-wasm-link" ]; then
  say "Installing build tools (emscripten, openjdk-tools)"
  "$MAMBA" create -y -q -p "$TOOLS" -c "$EF_CHANNEL" -c conda-forge openjdk-tools
fi
if [ ! -f "$JVM/lib/wasm-native/libjvm.a" ]; then
  say "Installing OpenJDK 21 for emscripten-wasm32"
  "$MAMBA" create -y -q -p "$JVM" --platform emscripten-wasm32 -c "$EF_CHANNEL" -c conda-forge openjdk21
fi
if [ -z "${JAVA_HOME:-}" ] || ! "$JAVA_HOME/bin/javac" -version 2>&1 | grep -qE 'javac (2[1-9]|[3-9][0-9])'; then
  if [ ! -x "$WORK/env-jdk/bin/javac" ]; then
    say "Installing a host JDK 21 (conda-forge openjdk)"
    "$MAMBA" create -y -q -p "$WORK/env-jdk" -c conda-forge "openjdk=21"
  fi
  JAVA_HOME="$WORK/env-jdk"
  [ -d "$JAVA_HOME/lib/jvm/bin" ] && JAVA_HOME="$JAVA_HOME/lib/jvm"
fi
export JAVA_HOME
export PATH="$TOOLS/bin:$JAVA_HOME/bin:$PATH"

# ---------------------------------------------------------------- 2. FFDec release
REL="$WORK/ffdec-$FFDEC_VERSION"
if [ ! -f "$REL/ffdec.jar" ]; then
  say "Downloading FFDec $FFDEC_VERSION"
  mkdir -p "$REL"
  curl -fL -o "$WORK/ffdec_$FFDEC_VERSION.zip" \
    "https://github.com/jindrapetrik/jpexs-decompiler/releases/download/version$FFDEC_VERSION/ffdec_$FFDEC_VERSION.zip"
  (cd "$REL" && unzip -q -o "$WORK/ffdec_$FFDEC_VERSION.zip")
fi

# ---------------------------------------------------------------- 3. jars
say "Preparing jars"
VMAPP="$WORK/vmapp"
rm -rf "$VMAPP"; mkdir -p "$VMAPP/lib" "$VMAPP/flashlib"
UNSIGNED="$WORK/unsigned"; rm -rf "$UNSIGNED"; mkdir -p "$UNSIGNED/lib"
python3 "$HERE/tools/strip_sig.py" "$REL/ffdec.jar" "$UNSIGNED/ffdec.jar"
cp "$REL"/lib/*.jar "$UNSIGNED/lib/"
python3 "$HERE/tools/strip_sig.py" "$REL/lib/ffdec_lib.jar" "$UNSIGNED/lib/ffdec_lib.jar"
python3 "$HERE/tools/store_jar.py" "$UNSIGNED/ffdec.jar" "$VMAPP/ffdec.jar"
for j in "$UNSIGNED"/lib/*.jar; do python3 "$HERE/tools/store_jar.py" "$j" "$VMAPP/lib/$(basename "$j")"; done
cp "$REL"/flashlib/* "$VMAPP/flashlib/"

# ---------------------------------------------------------------- 4. launcher
say "Building the launcher"
LCLS="$WORK/launcher-classes"; rm -rf "$LCLS"; mkdir -p "$LCLS/ffdecweb"
javac -nowarn -d "$WORK" "$HERE/launcher/CharsetScan.java"
java -cp "$WORK" CharsetScan > "$LCLS/ffdecweb/charsets.txt"
javac --release 21 -nowarn -d "$LCLS" -cp "$UNSIGNED/ffdec.jar:$UNSIGNED/lib/*" "$HERE"/launcher/src/ffdecweb/*.java
printf 'Main-Class: ffdecweb.WebMain\nClass-Path: ffdec.jar\nEnable-Native-Access: ALL-UNNAMED\n' > "$WORK/launcher.mf"
jar cfm0 "$VMAPP/ffdec-web.jar" "$WORK/launcher.mf" -C "$LCLS" .

# ---------------------------------------------------------------- 5. runtime
say "Linking the WebAssembly runtime"
RT="$WORK/runtime"; rm -rf "$RT"; mkdir -p "$RT"
emcc -c -O2 -pthread -I"$JVM/include" "$HERE/runtime/wasmfix.c" -o "$WORK/wasmfix.o"
openjdk21-wasm-link --prefix "$JVM" --module -o "$RT/openjdk21.js" -- \
  --profiling-funcs "$WORK/wasmfix.o" \
  -Wl,--wrap=XGetImage -Wl,--wrap=XCreateImage -Wl,--wrap=hb_jdk_font_create -Wl,--wrap=hb_font_set_funcs

# ---------------------------------------------------------------- 6. smaller JRE
say "Making a smaller Java runtime image"
MODS_DIR="$WORK/jdk-modules"; rm -rf "$MODS_DIR" "$WORK/jre-slim"
jimage extract --dir "$MODS_DIR" "$JVM/jdk-wasm/lib/modules"
# jdeps of FFDec: java.base,java.compiler,java.desktop,java.logging,java.scripting,jdk.unsupported;
# the rest are service providers or modules loaded by name at run time.
MODULES=java.base,java.compiler,java.desktop,java.logging,java.scripting,jdk.unsupported,\
jdk.charsets,jdk.zipfs,java.prefs,java.xml,java.datatransfer,jdk.unsupported.desktop,\
jdk.crypto.ec,java.naming,java.sql,java.management,jdk.accessibility,java.instrument
# no --compress: the pack is gzipped for transfer, and uncompressed classes load faster
jlink --module-path "$MODS_DIR" --add-modules "$MODULES" --disable-plugin generate-jli-classes \
  --output "$WORK/jre-slim"
python3 "$HERE/tools/pack_jre.py" "$JVM/share/openjdk21-wasm" "$RT" \
  --modules "$WORK/jre-slim/lib/modules" --drop lib/ct.sym

# ---------------------------------------------------------------- 7. dist
say "Assembling $OUT"
rm -rf "$OUT"; mkdir -p "$OUT/runtime" "$OUT/app" "$OUT/licenses"
cp "$RT"/openjdk21.js "$RT"/openjdk21.wasm "$RT"/openjdk21-jre.json "$RT"/openjdk21-jre.data.gz "$OUT/runtime/"
python3 "$HERE/tools/pack_app.py" "$VMAPP" "$OUT/app" --gzip
sed "s/@FFDEC_VERSION@/$FFDEC_VERSION/g" "$HERE/web/index.html" > "$OUT/index.html"
cp "$HERE/web/ffdec-web.js" "$HERE/web/coi-serviceworker.js" "$OUT/"
cp "$REL/icon.png" "$OUT/icon.png"
# licences: FFDec and its libraries, OpenJDK, DejaVu fonts, this port
cp "$REL/license.txt" "$OUT/licenses/ffdec-license.txt"
cp "$REL"/lib/*.license.txt "$OUT/licenses/" 2>/dev/null || true
cp -r "$JVM/jdk-wasm/legal" "$OUT/licenses/openjdk"
cp "$JVM/jdk-wasm/lib/fonts/LICENSE-DejaVu" "$OUT/licenses/" 2>/dev/null || true
cp "$HERE/LICENSE" "$OUT/licenses/ffdec-web-LICENSE.txt" 2>/dev/null || true
python3 "$HERE/tools/licenses_index.py" "$OUT/licenses"
# static hosting helpers: headers for hosts that read _headers (Netlify, Cloudflare Pages);
# coi-serviceworker.js covers the others (GitHub Pages)
printf '/*\n  Cross-Origin-Opener-Policy: same-origin\n  Cross-Origin-Embedder-Policy: require-corp\n  Cross-Origin-Resource-Policy: same-origin\n' > "$OUT/_headers"
touch "$OUT/.nojekyll"
cp "$TOOLS/share/openjdk-tools/serve.py" "$HERE/tools/serve.py" 2>/dev/null || true

du -sh "$OUT"; ls -la "$OUT" "$OUT/runtime" "$OUT/app"
say "Done: $OUT"
if [ "$SERVE" = 1 ]; then
  python3 "$TOOLS/share/openjdk-tools/serve.py" "$OUT" 8000
fi
