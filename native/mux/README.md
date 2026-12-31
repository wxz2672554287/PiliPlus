# native/mux — pili_mux 精简 FFmpeg 流复制内核

LGPL-2.1-or-later 的 C ABI 动态/静态库（Dart FFI 调用），只做**封装/流复制（stream copy）**，绝不转码、不联网、不删除输入文件。
对应 Dart 实现：`lib/services/mux/native_mux_engine.dart`；接口契约：`lib/services/mux/mux_engine.dart`。

## 固定版本

| 项目 | 值 |
| --- | --- |
| FFmpeg | **8.0.4**（tag `n8.0.4`，commit `254f19d922331abe208bd4f0b7df0fb0d493fd4a`） |
| 源码 tar | `https://ffmpeg.org/releases/ffmpeg-8.0.4.tar.xz` |
| tar SHA-256 | `4ac09a40b68b0d5328c195b264ed92021d821bfc26dfba80c3be25c47aec2e3a` |
| 许可 | LGPL version 2.1 or later（`--disable-gpl --disable-version3 --disable-nonfree`，源码见 `native/mux/LICENSE` 与 `THIRD_PARTY_NOTICES.md`） |

## 启用的 FFmpeg 组件（其余全部 `--disable-everything`）

- 协议：`file`
- demuxer：`mov`（MP4/MOV/M4A/M4S）、`matroska`（MKV/WebM）、`flac`、`aac`、`mp3`
- muxer：`mp4`、`ipod`（m4a）、`matroska`（mkv）、`flac`
- parser：aac/h264/hevc/av1/flac/ac3/eac3/mpegaudio/vp9
- bsf：`aac_adtstoasc`、`h264_mp4toannexb`、`hevc_mp4toannexb`（muxer 自动 BSF 由 `AVFMT_FLAG_AUTO_BSF` 开启）
- **未启用**任何 decoder / encoder / filter / 网络 / 外部库；不链接 GPL 组件。

## C ABI

头文件：`native/mux/include/pili_mux.h`。导出符号：

`pili_mux_version` / `pili_mux_create` / `pili_mux_start` / `pili_mux_poll` /
`pili_mux_get_progress` / `pili_mux_get_error` / `pili_mux_cancel` / `pili_mux_destroy` /
`pili_mux_set_cancel_flag` / `pili_mux_probe`

### 运行模型

- `pili_mux_create(inputs, count, output, container, cancel_flag, errbuf, size)`：校验参数并复制路径，返回不透明 handle。
- `pili_mux_start`：启动原生工作线程；`pili_mux_poll` 返回 `RUNNING=0 / DONE=1 / FAILED=2 / CANCELED=3`。
- `pili_mux_get_progress`：`written` 为当前输出已写字节（`avio_tell`），`total` 为输入文件字节和；成功后两者均为最终输出大小。
- 取消：Dart 主 isolate 轮询 `isCancelled`，通过 `pili_mux_set_cancel_flag` 原子写共享 32 位标志；原生线程在读写包循环间检查。取消/失败时关闭输出并**删除本次产生的输出文件**，绝不触碰输入。
- `pili_mux_probe`：只读探测，返回 `has_video/has_audio/duration_us/codec 名列表`；duration 未知为 `-1`。
- 错误码：1 invalid_argument / 2 input_open / 3 no_stream / 4 unsupported_codec / 5 container / 6 mux / 7 write / 8 verify / 9 canceled / 10 oom / 11 thread / 12 internal，Dart 侧映射为稳定字符串 code。

## 封装行为

- **一律流复制**：`avformat_open_input` → 选首个非封面视频流和首个音频流 → `avcodec_parameters_copy` → 写出（单输入按解复用顺序 `av_write_frame`，多输入按 DTS 归并后 `av_interleaved_write_frame`），没有任何 decoder/encoder/filter。
- **输入**：`[video, audio]`（顺序不敏感，按流类型选择）或单文件（单轨视频/单轨音频/含双轨的普通 MP4/MKV）。分片 `m4s`（`moof`）与普通 MP4 均可作为输入。
- **容器与 codec 选择**（不兼容时抛 `MuxException`，由调用方回退另一容器或报错）：
  - `mp4`：视频 h264/hevc/av1/vp9，音频 aac/eac3/ac3/alac/mp3；允许纯音频 mp4。
  - `m4a`：仅音频，aac/eac3/ac3/alac/mp3（`ipod` muxer）；**不允许 flac**（返回 `unsupported_codec`，提示改用 mkv/flac）。
  - `mkv`：视频 h264/hevc/av1/vp9/vp8/mpeg4/mpeg2video；音频 aac/eac3/ac3/flac/opus/vorbis/alac/mp3/dts/truehd/pcm；FLAC 音频（含带视频的 HEVC/H.264 + FLAC）→ MKV。
  - `flac`：仅单音频 flac。
- **杜比视界 / HDR**：`codecpar->coded_side_data` 由 `avcodec_parameters_copy` 原样复制，包括 `AV_PKT_DATA_DOVI_CONF`（dvcC/dvvC）、`MASTERING_DISPLAY_METADATA`、`CONTENT_LIGHT_LEVEL`。MP4 muxer 设置 `strict_std_compliance = FF_COMPLIANCE_UNOFFICIAL`（等价 `-strict unofficial`）后写出 `dvcC/dvvC`；HEVC codec tag 保持输入 MP4 的 `hvc1/hev1/dvh1`（输入为 MKV 无 tag 时由 FFmpeg 规则选 `hev1`）；MKV 由 matroska muxer 写 `BlockAdditionMapping` 与 HDR 色彩/静态元数据。
- **时间轴**：
  - 音画共享全局原点，绝不各自归零：mp4/m4a 取各输入 `start_time` 的最小值（微秒），mkv/flac 取各输入首包 DTS 的最小值，然后从每个包的 PTS/DTS 中减去同一原点（按各流 time_base 缩放）。
  - 结果：音频 250ms 起始偏移保留（例：视频 start 0.08s + 音频 start 0.228s → 输出视频首 PTS 0、DTS -0.08s（edit list），音频首 PTS 0.148s，相对偏移不变）；B 帧 PTS/DTS 相对关系保留；AAC priming 通过 MP4 负 DTS / edit list（`AVFMT_TS_NEGATIVE` + `avoid_negative_ts=auto`）保留。
  - 多输入采用按 DTS 归并的 1 包缓动交错写出；单输入按解复用顺序写出。
  - Matroska 音频包可能不带 duration，且禁用解码器后 libavcodec 不会从 AudioSpecificConfig 填 AAC 的 `frame_size`；输出流对 AAC 兜底 `frame_size=1024`，缺 duration 的音频包按帧长折算并补齐，保证 MP4 写出最后一包（否则 mov muxer 会因末包时长为 0 丢弃它）。
- **写后校验**：`av_write_trailer` + `avio_closep` 后，用同一 probe 实现检查输出：非空、预期轨道存在、时长 > 0、时长与输入估算值偏差在 `max(1.5s, 14%)` 内；失败返回 `verify_failed` 并删除输出文件，不会产生伪成功文件。
- 输出路径与任一输入路径相同会被拒绝（`invalid_argument`）。

## 构建

脚本均在 `native/mux/scripts/`，网络下载可用 `PILI_MUX_PROXY=http://127.0.0.1:7897`（CI 不设置则直连）。缓存目录默认 `native/mux/build/cache`，可用 `PILI_MUX_CACHE_DIR` 覆盖（tar 与解压源码目录）。校验 SHA-256 后解压。

| 平台 | 命令 | 产物 |
| --- | --- | --- |
| Windows x64 | `bash native/mux/scripts/build_windows.sh`（需要 MinGW-w64 gcc/mingw32-make） | `native/mux/build/out/windows/pili_mux.dll`；CMake POST_BUILD 自动复制到 exe 同目录 |
| Android arm64-v8a | `bash native/mux/scripts/build_android.sh`（需要 NDK r27+，`ANDROID_NDK_HOME` 或 `ANDROID_NDK_LATEST_HOME`） | `native/mux/build/out/android/arm64-v8a/libpili_mux.so` + 复制到 `android/app/src/main/jniLibs/arm64-v8a/libpili_mux.so`（Gradle 自动打包进 APK）；链接参数 `-Wl,-z,max-page-size=16384 -Wl,-z,common-page-size=16384` |
| iOS arm64（iOS 14+） | `bash native/mux/scripts/build_ios.sh`（需要 macOS + Xcode） | `native/mux/build/out/ios/libpili_mux.a` + `PiliMux.xcframework`；并复制到 `ios/pili_mux/` 供 Podspec 使用 |

Android 仅 arm64-v8a 提供 `libpili_mux.so`；armeabi-v7a / x86_64 APK 未包含该库，Dart 会抛 `MuxException('engine_unavailable')`（UI 需提示或禁用合并）。

### Windows
- `gcc` 脚本自动搜索常见 MinGW 路径（`C:/mingw64/bin`、MSYS2、Chocolatey 等），也可用 `CC=` 指定。
- `pili_mux.dll` 使用 `-static -static-libgcc` 链接 MinGW 运行时（含 posix 线程模型的 `libwinpthread`），**不依赖 `libwinpthread-1.dll`/`libgcc_s_*.dll` 等 MinGW DLL**；只依赖 Windows 系统 DLL（`KERNEL32`、`bcrypt`、UCRT `api-ms-win-crt-*` 或 `msvcrt`）。`build_windows.sh` 链接后用 `objdump -p` 检查导入表，如再出现 MinGW 运行时 DLL 会直接构建失败。
- `native/mux/scripts/smoke_windows.ps1`：把 DLL 复制到空临时目录、清空 PATH 中的 MinGW/工具链路径后，用 `LoadLibraryW` 加载、检查 10 个导出并调用 `pili_mux_version()` 返回 `8.0.4`；`mux-native.yml` 的 Windows job 和 `win_x64.yml` 打包前都会执行。
- 手动验证：`PILI_MUX_LIB=native/mux/build/out/windows/pili_mux.dll flutter test test/services/mux`；正式运行时 `DynamicLibrary.open` 优先加载 exe 同目录的 `pili_mux.dll`。

### Android
1. 构建前运行 `build_android.sh`（CI 的 android job 在清理 NDK 之前执行）。
2. Gradle 使用 `src/main/jniLibs` 默认源集；`packagingOptions.jniLibs.useLegacyPackaging = true` 会把 `.so` 解压安装。
3. Dart 侧 `DynamicLibrary.open('libpili_mux.so')`。

### iOS
1. 构建前运行 `build_ios.sh`，生成并复制 `ios/pili_mux/libpili_mux.a` 与 `PiliMux.xcframework`。
2. `ios/Podfile` 在检测到 `libpili_mux.a` 时自动加入本地 pod `pili_mux`（`ios/pili_mux/pili_mux.podspec`）。
3. Podspec 通过 `user_target_xcconfig` 给 Runner 加 `-force_load <abs path>/libpili_mux.a` 以及 `-Wl,-u,_pili_mux_<入口>`（全部 10 个 C 入口）。`-force_load` 把归档全部成员拉入链接，`-u` 把这些入口标记为链接根，防止 Release 的 `DEAD_CODE_STRIPPING` 将无原生引用的 C 函数剥离；Dart 用 `DynamicLibrary.process()` 查找 `pili_mux_*`。导出函数定义与头文件均带 `PILI_MUX_API`（default visibility），不会被 `-fvisibility=hidden` 隐藏。
4. 若缺少 `libpili_mux.a`，Podfile 跳过 pod，构建仍可进行，但运行时 FFI 抛 `engine_unavailable`。**未实现 AVFoundation passthrough 降级**（见交付报告未完成项；静态链接受阻时需补实现，且须对 FLAC/MKV/DV 明确抛不支持错误）。
5. 当前仓库未提交 iOS 二进制；CI macOS runner 上由 `build_ios.sh` 现场构建，iOS 14+ 兼容性与链接需在 CI/真机验证。

## 测试

- `test/services/mux/mux_engine_test.dart`：纯 Dart（节流逻辑、参数校验、fake engine 契约/取消）。
- `test/services/mux/native_mux_fixture_test.dart`：需要本机存在 `pili_mux.dll`（或 `PILI_MUX_LIB`）与 `ffmpeg`，自动跳过否则。生成 fixture 并校验：H.264+AAC、HEVC+AAC、AV1+AAC、FLAC→MKV、EAC3、HEVC DV/AAC（手工注入 dvcC）、B 帧 PTS/DTS、250ms 音频偏移、分片 m4s 与普通 MP4 输入、损坏/截断/仅单轨、取消、输出不可写、逐包哈希与 PTS。
- 本地运行：`flutter test test/services/mux`（Windows 需先 `build_windows.sh`）。
- 诊断：设置 `PILI_MUX_DEBUG=1`（或 `trace`）后 FFmpeg 及内核调试日志打印到 stderr；默认静默。
- 集成：`main.dart` 中 `import 'package:PiliPlus/services/mux/native_mux_engine.dart';` 后设置 `muxEngineFactory = createNativeMuxEngine;`（或 `NativeMuxEngine.new`），再调用 `LocalMuxService(engine: muxEngineFactory?.call())`；未注入时 UI 仍提示内核未就绪。
