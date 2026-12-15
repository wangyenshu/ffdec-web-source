#!/usr/bin/env bash
# Build the WebAssembly version of JPEXS Free Flash Decompiler into dist/.
#
#   ./build.sh            build
#   ./build.sh --serve    build, then serve dist/ on http://127.0.0.1:8000/
#
# Environment variables (optional):
#   FFDEC_VERSION    FFDec release                 default: 26.6.0
#   WORK, OUT        scratch and output directory  default: ./.build, ./dist
#   JAVA_HOME        JDK 21                        default: installed from conda-forge
#   MAMBA            micromamba binary             default: downloaded
#   OPENJDK21_SPEC   runtime package               default: openjdk21=21.0.10=*_1
#   TOOLS_SPEC       tools package                 default: openjdk-tools=0.2.0
#   SOURCE_URL       source link shown in the page default: https://github.com/wangyenshu/ffdec-web-source
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
FFDEC_VERSION="${FFDEC_VERSION:-26.6.0}"
WORK="${WORK:-$HERE/.build}"
OUT="${OUT:-$HERE/dist}"
OPENJDK21_SPEC="${OPENJDK21_SPEC:-openjdk21=21.0.10=*_1}"
TOOLS_SPEC="${TOOLS_SPEC:-openjdk-tools=0.2.0}"
SOURCE_URL="${SOURCE_URL:-https://github.com/wangyenshu/ffdec-web-source}"
EF_CHANNEL="https://repo.prefix.dev/emscripten-forge-4x"
JAR_DATE="2000-01-01T00:00:00Z"   # fixed entry time in the launcher jar (reproducible output)
SERVE=0
[ "${1:-}" = "--serve" ] && SERVE=1

say() { printf '\n== %s\n' "$*"; }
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
  say "Installing $TOOLS_SPEC"
  "$MAMBA" create -y -q -p "$TOOLS" -c "$EF_CHANNEL" -c conda-forge "$TOOLS_SPEC"
fi
if [ ! -f "$JVM/lib/wasm-native/libjvm.a" ]; then
  say "Installing $OPENJDK21_SPEC (emscripten-wasm32)"
  "$MAMBA" create -y -q -p "$JVM" --platform emscripten-wasm32 -c "$EF_CHANNEL" -c conda-forge "$OPENJDK21_SPEC"
fi
# jlink only accepts a java.base of its own feature release, so the host JDK must be 21.
if [ -z "${JAVA_HOME:-}" ] || ! "$JAVA_HOME/bin/javac" -version 2>&1 | grep -qE '^javac 21([.+-]|$)'; then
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
rm -f "$VMAPP/ffdec-web.jar"
jar --create --file "$VMAPP/ffdec-web.jar" --manifest "$WORK/launcher.mf" --no-compress \
  --date="$JAR_DATE" -C "$LCLS" .

# ---------------------------------------------------------------- 5. runtime
say "Linking the WebAssembly runtime"
RT="$WORK/runtime"; rm -rf "$RT"; mkdir -p "$RT"
emcc -c -O2 -pthread -I"$JVM/include" "$HERE/runtime/wasmfix.c" -o "$WORK/wasmfix.o"
openjdk21-wasm-link --prefix "$JVM" --module -o "$RT/openjdk21.js" -- \
  --profiling-funcs "$WORK/wasmfix.o" \
  -Wl,--wrap=XGetImage -Wl,--wrap=XCreateImage -Wl,--wrap=hb_jdk_font_create -Wl,--wrap=hb_font_set_funcs

# ---------------------------------------------------------------- 6. smaller JRE
say "Building a smaller Java runtime image"
MODS_DIR="$WORK/jdk-modules"; rm -rf "$MODS_DIR" "$WORK/jre-slim"
jimage extract --dir "$MODS_DIR" "$JVM/jdk-wasm/lib/modules"
# jdeps reports java.base, java.compiler, java.desktop, java.logging, java.scripting and
# jdk.unsupported; the others are service providers or are loaded by name at run time.
MODULES=java.base,java.compiler,java.desktop,java.logging,java.scripting,jdk.unsupported,\
jdk.charsets,jdk.zipfs,java.prefs,java.xml,java.datatransfer,jdk.unsupported.desktop,\
jdk.crypto.ec,java.naming,java.sql,java.management,jdk.accessibility,java.instrument
# No --compress: the pack is gzipped for transfer, and uncompressed classes load faster.
jlink --module-path "$MODS_DIR" --add-modules "$MODULES" --disable-plugin generate-jli-classes \
  --output "$WORK/jre-slim"
python3 "$HERE/tools/pack_jre.py" "$JVM/share/openjdk21-wasm" "$RT" \
  --modules "$WORK/jre-slim/lib/modules" --drop lib/ct.sym

# ---------------------------------------------------------------- 7. dist
say "Assembling $OUT"
rm -rf "$OUT"; mkdir -p "$OUT/runtime" "$OUT/app" "$OUT/licenses"
cp "$RT"/openjdk21.js "$RT"/openjdk21.wasm "$RT"/openjdk21-jre.json "$RT"/openjdk21-jre.data.gz "$OUT/runtime/"
python3 "$HERE/tools/pack_app.py" "$VMAPP" "$OUT/app" --gzip
sed -e "s|@FFDEC_VERSION@|$FFDEC_VERSION|g" -e "s|@SOURCE_URL@|$SOURCE_URL|g" \
  "$HERE/web/index.html" > "$OUT/index.html"
cp "$HERE/web/ffdec-web.js" "$HERE/web/coi-serviceworker.js" "$OUT/"
cp "$REL/icon.png" "$OUT/icon.png"
# licences: FFDec and its libraries, OpenJDK, DejaVu fonts, this repository
cp "$REL/license.txt" "$OUT/licenses/ffdec-license.txt"
cp "$REL"/lib/*.license.txt "$OUT/licenses/" 2>/dev/null || true
cp -r "$JVM/jdk-wasm/legal" "$OUT/licenses/openjdk"
cp "$JVM/jdk-wasm/lib/fonts/LICENSE-DejaVu" "$OUT/licenses/" 2>/dev/null || true
cp "$HERE/LICENSE" "$OUT/licenses/ffdec-web-LICENSE.txt"
python3 "$HERE/tools/licenses_index.py" "$OUT/licenses"
# _headers sets COOP/COEP on hosts that read it (Netlify, Cloudflare Pages); elsewhere
# (GitHub Pages) coi-serviceworker.js provides cross-origin isolation.
printf '/*\n  Cross-Origin-Opener-Policy: same-origin\n  Cross-Origin-Embedder-Policy: require-corp\n  Cross-Origin-Resource-Policy: same-origin\n' > "$OUT/_headers"
touch "$OUT/.nojekyll"

du -sh "$OUT"
say "Done: $OUT"
if [ "$SERVE" = 1 ]; then
  python3 "$HERE/tools/serve.py" "$OUT" 8000
fi
