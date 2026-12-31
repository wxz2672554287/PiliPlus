#!/usr/bin/env bash
# Builds a minimal, LGPL-only FFmpeg static library set for pili_mux.
#
# Pinned source: FFmpeg 8.0.4 (tag n8.0.4, commit
# 254f19d922331abe208bd4f0b7df0fb0d493fd4a), tarball sha256
# 4ac09a40b68b0d5328c195b264ed92021d821bfc26dfba80c3be25c47aec2e3a.
#
# Enabled: file protocol; mov/matroska/flac/aac/mp3 demuxers;
# mp4/ipod/matroska/flac muxers; aac/h264/hevc/av1/flac/ac3/eac3/mpegaudio/vp9
# parsers; aac_adtstoasc/h264_mp4toannexb/hevc_mp4toannexb bitstream filters.
# Disabled: all decoders/encoders, all filters, network, GPL, version3,
# nonfree, external libraries.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MUX_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

FFMPEG_VERSION="8.0.4"
FFMPEG_COMMIT="254f19d922331abe208bd4f0b7df0fb0d493fd4a"
FFMPEG_SHA256="4ac09a40b68b0d5328c195b264ed92021d821bfc26dfba80c3be25c47aec2e3a"
FFMPEG_URL="https://ffmpeg.org/releases/ffmpeg-${FFMPEG_VERSION}.tar.xz"

TARGET=""
PREFIX=""
JOBS="${PILI_MUX_JOBS:-}"
ANDROID_API="${ANDROID_API_LEVEL:-24}"
IOS_MIN_VERSION="${IOS_MIN_VERSION:-14.0}"

usage() {
  echo "usage: $0 --target windows|android|ios [--prefix DIR] [--jobs N]" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --target) TARGET="${2:-}"; shift 2 ;;
    --prefix) PREFIX="${2:-}"; shift 2 ;;
    --jobs) JOBS="${2:-}"; shift 2 ;;
    -h|--help) usage ;;
    *) echo "unknown argument: $1" >&2; usage ;;
  esac
done

[ -n "$TARGET" ] || usage
if [ -z "$PREFIX" ]; then
  PREFIX="$MUX_DIR/build/ffmpeg/${TARGET}-install"
fi

if [ -z "$JOBS" ]; then
  if command -v nproc >/dev/null 2>&1; then
    JOBS="$(nproc)"
  elif command -v sysctl >/dev/null 2>&1; then
    JOBS="$(sysctl -n hw.ncpu)"
  else
    JOBS=4
  fi
fi

# On Windows Git Bash, make sure MinGW tools are reachable.
if [ "$TARGET" = "windows" ]; then
  for d in /c/mingw64/bin /mingw64/bin /c/msys64/mingw64/bin /c/tools/mingw64/bin /c/ProgramData/mingw64/bin; do
    if [ -x "$d/gcc" ] || [ -x "$d/gcc.exe" ]; then
      export PATH="$d:$PATH"
    fi
  done
fi

MAKE_BIN=""
if command -v make >/dev/null 2>&1; then
  MAKE_BIN="make"
elif command -v gmake >/dev/null 2>&1; then
  MAKE_BIN="gmake"
elif command -v mingw32-make >/dev/null 2>&1; then
  MAKE_BIN="mingw32-make"
else
  echo "error: make (or mingw32-make) is required" >&2
  exit 1
fi

CACHE_DIR="${PILI_MUX_CACHE_DIR:-$MUX_DIR/build/cache}"
TARBALL="$CACHE_DIR/ffmpeg-$FFMPEG_VERSION.tar.xz"
SRC_DIR="$CACHE_DIR/ffmpeg-$FFMPEG_VERSION"
LOG_DIR="$MUX_DIR/build/logs"
mkdir -p "$CACHE_DIR" "$PREFIX" "$LOG_DIR"

sha256_of() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  else
    shasum -a 256 "$1" | awk '{print $1}'
  fi
}

if [ ! -f "$TARBALL" ]; then
  echo ">> downloading FFmpeg $FFMPEG_VERSION from $FFMPEG_URL"
  CURL_ARGS=(-fL --retry 3 --connect-timeout 30 -o "$TARBALL.tmp" "$FFMPEG_URL")
  if [ -n "${PILI_MUX_PROXY:-}" ]; then
    CURL_ARGS=(-x "$PILI_MUX_PROXY" "${CURL_ARGS[@]}")
  fi
  if command -v curl >/dev/null 2>&1; then
    curl "${CURL_ARGS[@]}"
  else
    echo "error: curl is required to download FFmpeg source" >&2
    exit 1
  fi
  mv "$TARBALL.tmp" "$TARBALL"
fi

ACTUAL_SHA="$(sha256_of "$TARBALL")"
if [ "$ACTUAL_SHA" != "$FFMPEG_SHA256" ]; then
  echo "error: FFmpeg tarball sha256 mismatch: got $ACTUAL_SHA" >&2
  echo "       expected $FFMPEG_SHA256 ($TARBALL)" >&2
  exit 1
fi

if [ ! -d "$SRC_DIR" ] || [ ! -f "$SRC_DIR/configure" ]; then
  echo ">> extracting FFmpeg $FFMPEG_VERSION"
  tar -xJf "$TARBALL" -C "$CACHE_DIR"
fi

COMMON_ARGS=(
  --disable-everything
  --disable-programs
  --disable-doc
  --disable-debug
  --disable-network
  --disable-gpl
  --disable-version3
  --disable-nonfree
  --disable-autodetect
  --disable-zlib
  --disable-bzlib
  --disable-lzma
  --disable-iconv
  --disable-sdl2
  --disable-avdevice
  --disable-avfilter
  --disable-swscale
  --enable-pic
  --enable-protocol=file
  --enable-demuxer=mov,matroska,flac,aac,mp3
  --enable-muxer=mp4,matroska,flac,ipod
  --enable-parser=aac,h264,hevc,av1,flac,ac3,eac3,mpegaudio,vp9
  --enable-bsf=aac_adtstoasc,h264_mp4toannexb,hevc_mp4toannexb
  --prefix="$PREFIX"
  --pkg-config=false
)

TARGET_ARGS=()
case "$TARGET" in
  windows)
    CC_BIN="${CC:-gcc}"
    if ! command -v "$CC_BIN" >/dev/null 2>&1; then
      echo "error: MinGW-w64 gcc not found; install mingw-w64 or run on windows-latest" >&2
      exit 1
    fi
    TARGET_ARGS=(
      --target-os=mingw32
      --arch=x86_64
      --cc="$CC_BIN"
      --disable-x86asm
      --extra-cflags="-O2 -fvisibility=hidden"
    )
    ;;
  android)
    NDK=""
    for cand in "${ANDROID_NDK_LATEST_HOME:-}" "${ANDROID_NDK_HOME:-}" "${ANDROID_NDK_ROOT:-}" "${ANDROID_NDK:-}"; do
      if [ -n "$cand" ] && [ -d "$cand/toolchains/llvm/prebuilt" ]; then
        NDK="$cand"
        break
      fi
    done
    if [ -z "$NDK" ]; then
      for sdk in "${ANDROID_HOME:-}" "${ANDROID_SDK_ROOT:-}" "/usr/local/lib/android/sdk" "$HOME/Android/Sdk"; do
        if [ -n "$sdk" ] && [ -d "$sdk/ndk" ]; then
          latest="$(ls -1 "$sdk/ndk" 2>/dev/null | sort -V | tail -1 || true)"
          if [ -n "$latest" ] && [ -d "$sdk/ndk/$latest/toolchains/llvm/prebuilt" ]; then
            NDK="$sdk/ndk/$latest"
            break
          fi
        fi
      done
    fi
    if [ -z "$NDK" ]; then
      echo "error: Android NDK not found (set ANDROID_NDK_HOME or ANDROID_NDK_LATEST_HOME)" >&2
      exit 1
    fi
    HOST_TAG="linux-x86_64"
    if [ "$(uname -s)" = "Darwin" ]; then
      HOST_TAG="darwin-x86_64"
    fi
    TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG"
    CC_BIN="$TOOLCHAIN/bin/aarch64-linux-android${ANDROID_API}-clang"
    if [ ! -x "$CC_BIN" ]; then
      echo "error: Android NDK clang not found at $CC_BIN" >&2
      exit 1
    fi
    TARGET_ARGS=(
      --target-os=android
      --arch=aarch64
      --cpu=armv8-a
      --enable-cross-compile
      --disable-asm
      --cc="$CC_BIN"
      --cxx="$TOOLCHAIN/bin/aarch64-linux-android${ANDROID_API}-clang++"
      --ar="$TOOLCHAIN/bin/llvm-ar"
      --nm="$TOOLCHAIN/bin/llvm-nm"
      --ranlib="$TOOLCHAIN/bin/llvm-ranlib"
      --strip="$TOOLCHAIN/bin/llvm-strip"
      --extra-cflags="-O2 -fPIC -ffunction-sections -fdata-sections -fvisibility=hidden"
      --extra-ldflags="-Wl,--gc-sections"
    )
    ;;
  ios)
    if ! command -v xcrun >/dev/null 2>&1; then
      echo "error: xcrun not found; iOS build requires macOS with Xcode" >&2
      exit 1
    fi
    SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
    CLANG_BIN="$(xcrun --sdk iphoneos -f clang)"
    # Configure compiles small probe binaries with the *host* compiler.
    # The iphoneos SDK clang targets arm64-apple-ios and cannot run on the
    # macOS host, so keep it strictly for target code and use macOS clang
    # (or an explicit HOST_CC override) for configure/build-time host tools.
    HOST_CLANG="${HOST_CC:-/usr/bin/clang}"
    if ! command -v "$HOST_CLANG" >/dev/null 2>&1; then
      HOST_CLANG="$(xcrun --sdk macosx -f clang)"
    fi
    if ! command -v "$HOST_CLANG" >/dev/null 2>&1; then
      echo "error: macOS host clang not found (set HOST_CC)" >&2
      exit 1
    fi
    case "$HOST_CLANG" in
      "$CLANG_BIN") echo "error: iOS host compiler must be macOS clang, not iphoneos clang" >&2; exit 1 ;;
    esac
    echo ">> iOS target CC: $CLANG_BIN"
    echo ">> iOS host CC:   $HOST_CLANG"
    TARGET_ARGS=(
      --target-os=darwin
      --arch=arm64
      --cpu=armv8-a
      --enable-cross-compile
      --disable-asm
      --cc="$CLANG_BIN"
      --host-cc="$HOST_CLANG"
      --extra-cflags="-arch arm64 -miphoneos-version-min=$IOS_MIN_VERSION -isysroot $SDK_PATH -O2 -fPIC -ffunction-sections -fdata-sections -fvisibility=hidden"
      --extra-ldflags="-arch arm64 -miphoneos-version-min=$IOS_MIN_VERSION -isysroot $SDK_PATH"
    )
    ;;
  *)
    echo "error: unsupported target '$TARGET'" >&2
    usage
    ;;
esac

# FFmpeg is configured and built in-tree at $SRC_DIR. This works with
# native Windows mingw32-make (which cannot include POSIX absolute paths from
# an out-of-tree Makefile) and with cross builds on Linux/macOS alike.
cd "$SRC_DIR"
TARGET_MARKER="$SRC_DIR/.pili_mux_build_target"
PREV_TARGET=""
if [ -f "$TARGET_MARKER" ]; then
  PREV_TARGET="$(cat "$TARGET_MARKER")"
fi
if [ "${PILI_MUX_FFMPEG_RECONFIGURE:-0}" = "1" ] || \
   { [ -n "$PREV_TARGET" ] && [ "$PREV_TARGET" != "$TARGET" ]; } || \
   { [ -z "$PREV_TARGET" ] && [ -f "$SRC_DIR/ffbuild/config.mak" ]; }; then
  if [ -f "$SRC_DIR/Makefile" ]; then
    echo ">> cleaning previous FFmpeg build in $SRC_DIR"
    "$MAKE_BIN" distclean > "$LOG_DIR/ffmpeg-${TARGET}.distclean.log" 2>&1 || true
  fi
  rm -f "$TARGET_MARKER"
  PREV_TARGET=""
fi

CONFIG_LOG="$LOG_DIR/ffmpeg-${TARGET}.configure.log"
BUILD_LOG="$LOG_DIR/ffmpeg-${TARGET}.build.log"
INSTALL_LOG="$LOG_DIR/ffmpeg-${TARGET}.install.log"
if [ ! -f ffbuild/config.mak ] || [ ! -f "$TARGET_MARKER" ]; then
  echo ">> configuring FFmpeg $FFMPEG_VERSION for $TARGET"
  "$SRC_DIR/configure" "${COMMON_ARGS[@]}" "${TARGET_ARGS[@]}" > "$CONFIG_LOG" 2>&1 || {
    echo "error: FFmpeg configure failed; see $CONFIG_LOG" >&2
    tail -30 "$CONFIG_LOG" >&2
    exit 1
  }
  printf '%s' "$TARGET" > "$TARGET_MARKER"
fi

echo ">> building FFmpeg $FFMPEG_VERSION ($TARGET, -j$JOBS)"
"$MAKE_BIN" -j"$JOBS" > "$BUILD_LOG" 2>&1 || {
  echo "error: FFmpeg build failed; see $BUILD_LOG" >&2
  tail -30 "$BUILD_LOG" >&2
  exit 1
}
"$MAKE_BIN" install > "$INSTALL_LOG" 2>&1 || {
  echo "error: FFmpeg install failed; see $INSTALL_LOG" >&2
  tail -30 "$INSTALL_LOG" >&2
  exit 1
}
echo ">> FFmpeg ready at $PREFIX"
