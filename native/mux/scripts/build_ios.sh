#!/usr/bin/env bash
# Builds libpili_mux.a + PiliMux.xcframework for iOS arm64 (iOS 14+).
# Requires macOS with Xcode command line tools.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MUX_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

if ! command -v xcrun >/dev/null 2>&1; then
  echo "error: xcrun not found; iOS pili_mux build requires macOS with Xcode" >&2
  exit 1
fi

IOS_MIN_VERSION="${IOS_MIN_VERSION:-14.0}"
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
CLANG_BIN="$(xcrun --sdk iphoneos -f clang)"

FF_PREFIX="$MUX_DIR/build/ffmpeg/ios-install"
bash "$SCRIPT_DIR/build_ffmpeg.sh" --target ios --prefix "$FF_PREFIX"

OUT_DIR="$MUX_DIR/build/out/ios"
mkdir -p "$OUT_DIR"

echo ">> compiling pili_mux for iOS arm64 (min ${IOS_MIN_VERSION})"
for src in pili_mux pili_mux_probe; do
  "$CLANG_BIN" -arch arm64 -miphoneos-version-min="$IOS_MIN_VERSION" -isysroot "$SDK_PATH" \
    -O2 -std=c11 -Wall -Wextra -Wno-unused-parameter -fPIC -fvisibility=hidden -DPILI_MUX_BUILD \
    -I"$MUX_DIR/include" -I"$MUX_DIR/src" -I"$FF_PREFIX/include" \
    -c "$MUX_DIR/src/$src.c" -o "$OUT_DIR/$src.o"
done

rm -f "$OUT_DIR/libpili_mux.a"
/usr/bin/libtool -static -o "$OUT_DIR/libpili_mux.a" \
  "$OUT_DIR/pili_mux.o" "$OUT_DIR/pili_mux_probe.o" \
  "$FF_PREFIX/lib/libavformat.a" "$FF_PREFIX/lib/libavcodec.a" \
  "$FF_PREFIX/lib/libswresample.a" "$FF_PREFIX/lib/libavutil.a"
/usr/bin/ranlib "$OUT_DIR/libpili_mux.a"

POD_DIR="$MUX_DIR/../../ios/pili_mux"
mkdir -p "$POD_DIR"
cp "$OUT_DIR/libpili_mux.a" "$POD_DIR/libpili_mux.a"

rm -rf "$OUT_DIR/PiliMux.xcframework" "$POD_DIR/PiliMux.xcframework"
xcodebuild -create-xcframework \
  -library "$OUT_DIR/libpili_mux.a" \
  -headers "$MUX_DIR/include" \
  -output "$OUT_DIR/PiliMux.xcframework"
cp -R "$OUT_DIR/PiliMux.xcframework" "$POD_DIR/PiliMux.xcframework"

echo ">> built $OUT_DIR/libpili_mux.a and PiliMux.xcframework"
ls -l "$OUT_DIR/libpili_mux.a"
