# 第三方许可与源码提供说明

`pili_mux.dll` / `libpili_mux.so` / `libpili_mux.a` 静态链接了以下 LGPL 组件：

- **FFmpeg 8.0.4**（tag `n8.0.4`，commit `254f19d922331abe208bd4f0b7df0fb0d493fd4a`）
  - 源码：https://ffmpeg.org/releases/ffmpeg-8.0.4.tar.xz
  - SHA-256：`4ac09a40b68b0d5328c195b264ed92021d821bfc26dfba80c3be25c47aec2e3a`
  - 许可：LGPL version 2.1 or later（`native/mux/LICENSE` 为 FFmpeg 的 `COPYING.LGPLv2.1` 原文）
  - 配置：`--disable-gpl --disable-version3 --disable-nonfree --disable-everything` + 仅启用 file 协议、mov/matroska/flac/aac/mp3 demuxer、mp4/ipod/matroska/flac muxer、aac/h264/hevc/av1/flac/ac3/eac3/mpegaudio/vp9 parser、aac_adtstoasc/h264_mp4toannexb/hevc_mp4toannexb bsf；无 decoder/encoder/filter/网络。
  - 未使用任何 GPL 或 nonfree 组件。

`native/mux` 的 C 封装与构建脚本同样以 LGPL-2.1-or-later 提供。

## 重新链接 / 替换库

静态链接 LGPL 库时，用户应能修改库并重新链接应用：

1. 修改 `native/mux/src/*.c`（或替换 FFmpeg 版本，见 `scripts/build_ffmpeg.sh` 中固定版本/哈希）。
2. 在对应平台运行 `native/mux/scripts/build_{windows,android,ios}.sh` 重新生成二进制。
3. Flutter 构建会自动使用新产物（Windows：exe 同目录 DLL；Android：`jniLibs/arm64-v8a/libpili_mux.so`；iOS：`-force_load` 的 `libpili_mux.a`）。

发布的安装包目录/归档中应随附本说明与 `native/mux/LICENSE`，并按 LGPL 要求在发布渠道提供对应源码或书面源码获取方式。
