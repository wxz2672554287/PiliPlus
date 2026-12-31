#!/usr/bin/env bash
# Builds pili_mux.dll (Windows x64, MinGW-w64) with a minimal LGPL FFmpeg.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MUX_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

for d in /c/mingw64/bin /mingw64/bin /c/msys64/mingw64/bin /c/tools/mingw64/bin /c/ProgramData/mingw64/bin /c/ProgramData/chocolatey/bin; do
  if [ -x "$d/gcc" ] || [ -x "$d/gcc.exe" ]; then
    export PATH="$d:$PATH"
  fi
done

CC_BIN="${CC:-gcc}"
if ! command -v "$CC_BIN" >/dev/null 2>&1; then
  echo "error: MinGW-w64 gcc not found (needed to build pili_mux.dll)" >&2
  exit 1
fi

FF_PREFIX="$MUX_DIR/build/ffmpeg/windows-install"
bash "$SCRIPT_DIR/build_ffmpeg.sh" --target windows --prefix "$FF_PREFIX"

nat() {
  if command -v cygpath >/dev/null 2>&1; then
    cygpath -m "$1"
  else
    printf '%s' "$1"
  fi
}

MUX_N="$(nat "$MUX_DIR")"
FF_N="$(nat "$FF_PREFIX")"
OUT_DIR="$MUX_DIR/build/out/windows"
mkdir -p "$OUT_DIR"
OUT_N="$(nat "$OUT_DIR")"

echo ">> building pili_mux.dll"
# Link the MinGW runtime (libgcc and, for posix-thread MinGW toolchains such
# as the CI's 16.2 posix-seh-ucrt, libwinpthread) statically. Without -static,
# FFmpeg's clock_gettime/nanosleep references import libwinpthread-1.dll;
# that DLL is not shipped with PiliPlus, and an older copy on the user's PATH
# lacks clock_gettime64/nanosleep64 (LoadLibrary error 127).
"$CC_BIN" -shared -static -static-libgcc -O2 -std=c11 -Wall -Wextra -Wno-unused-parameter \
  -fvisibility=hidden -DPILI_MUX_BUILD \
  -I"$MUX_N/include" -I"$MUX_N/src" -I"$FF_N/include" \
  "$MUX_N/src/pili_mux.c" "$MUX_N/src/pili_mux_probe.c" \
  -L"$FF_N/lib" -lavformat -lavcodec -lswresample -lavutil -lbcrypt \
  -o "$OUT_N/pili_mux.dll" -Wl,--out-implib,"$OUT_N/libpili_mux.dll.a"

echo ">> built $OUT_DIR/pili_mux.dll"
ls -l "$OUT_DIR/pili_mux.dll"

# Self-containment check: the installed app only ships pili_mux.dll and
# Windows system DLLs. Fail the build if a MinGW runtime DLL is still imported.
if command -v objdump >/dev/null 2>&1; then
  echo ">> pili_mux.dll DLL imports:"
  objdump -p "$OUT_N/pili_mux.dll" | awk '/DLL Name:/{print "   " $3}' | sort -u
  RUNTIME_DEPS="$(objdump -p "$OUT_N/pili_mux.dll" | awk '/DLL Name:/{print $3}' | grep -iE '^(libwinpthread|libgcc|libstdc\+\+|libssp|msys-|cygwin)' || true)"
  if [ -n "$RUNTIME_DEPS" ]; then
    echo "error: pili_mux.dll has non-self-contained MinGW runtime imports:" >&2
    echo "$RUNTIME_DEPS" >&2
    exit 1
  fi
else
  echo "warning: objdump not found; skipped pili_mux.dll import check" >&2
fi
