#!/usr/bin/env bash
# Builds libpili_mux.so for Android arm64-v8a only (16KB page aligned).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MUX_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

find_ndk() {
  local cand latest sdk
  for cand in "${ANDROID_NDK_LATEST_HOME:-}" "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK_ROOT:-}" "${ANDROID_NDK:-}"; do
    if [ -n "$cand" ] && [ -d "$cand/toolchains/llvm/prebuilt" ]; then
      printf '%s' "$cand"
      return 0
    fi
  done
  for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "/usr/local/lib/android/sdk" "$HOME/Android/Sdk"; do
    if [ -n "$sdk" ] && [ -d "$sdk/ndk" ]; then
      latest="$(ls -1 "$sdk/ndk" 2>/dev/null | sort -V | tail -1 || true)"
      if [ -n "$latest" ] && [ -d "$sdk/ndk/$latest/toolchains/llvm/prebuilt" ]; then
        printf '%s' "$sdk/ndk/$latest"
        return 0
      fi
    fi
  done
  return 1
}

NDK="$(find_ndk || true)"
if [ -z "$NDK" ]; then
  echo "error: Android NDK not found (set ANDROID_NDK_HOME or ANDROID_NDK_LATEST_HOME)" >&2
  exit 1
fi
HOST_TAG="linux-x86_64"
if [ "$(uname -s)" = "Darwin" ]; then
  HOST_TAG="darwin-x86_64"
fi
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG"
ANDROID_API_LEVEL="${ANDROID_API_LEVEL:-24}"
CC_BIN="$TOOLCHAIN/bin/aarch64-linux-android${ANDROID_API_LEVEL}-clang"
if [ ! -x "$CC_BIN" ]; then
  echo "error: NDK clang not found at $CC_BIN" >&2
  exit 1
fi

FF_PREFIX="$MUX_DIR/build/ffmpeg/android-install"
bash "$SCRIPT_DIR/build_ffmpeg.sh" --target android --prefix "$FF_PREFIX"

OUT_DIR="$MUX_DIR/build/out/android/arm64-v8a"
APP_JNI="$MUX_DIR/../../android/app/src/main/jniLibs/arm64-v8a"
mkdir -p "$OUT_DIR" "$APP_JNI"

# Export only the pili_mux_* C ABI: hides statically linked FFmpeg symbols so
# they cannot collide or be interposed by other media libraries in the APK.
cat > "$OUT_DIR/pili_mux.map" <<'EOF'
{
  global:
    pili_mux_*;
  local:
    *;
};
EOF

echo ">> building libpili_mux.so (arm64-v8a, 16KB page alignment)"
"$CC_BIN" -shared -O2 -std=c11 -Wall -Wextra -Wno-unused-parameter -fPIC \
  -fvisibility=hidden -ffunction-sections -fdata-sections -DPILI_MUX_BUILD \
  -I"$MUX_DIR/include" -I"$MUX_DIR/src" -I"$FF_PREFIX/include" \
  "$MUX_DIR/src/pili_mux.c" "$MUX_DIR/src/pili_mux_probe.c" \
  -L"$FF_PREFIX/lib" -Wl,--start-group -lavformat -lavcodec -lswresample -lavutil -Wl,--end-group \
  -lm -Wl,--gc-sections -Wl,--exclude-libs,ALL \
  -Wl,--version-script="$OUT_DIR/pili_mux.map" \
  -Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384 \
  -o "$OUT_DIR/libpili_mux.so"

cp "$OUT_DIR/libpili_mux.so" "$APP_JNI/libpili_mux.so"

READELF="$TOOLCHAIN/bin/llvm-readelf"
if [ -x "$READELF" ]; then
  echo ">> LOAD segment alignment:"
  "$READELF" -lW "$OUT_DIR/libpili_mux.so" | awk '/ LOAD / {print "   " $0}'
fi
echo ">> built $OUT_DIR/libpili_mux.so"
ls -l "$OUT_DIR/libpili_mux.so" "$APP_JNI/libpili_mux.so"
