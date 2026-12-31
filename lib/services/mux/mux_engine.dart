// lib/services/mux/mux_engine.dart
class MuxException implements Exception {
  final String code;
  final String message;
  const MuxException(this.code, this.message);
  @override
  String toString() => "MuxException($code): $message";
}

class MuxProbeResult {
  final bool hasVideo;
  final bool hasAudio;
  final Duration? duration;
  final List<String> videoCodecs;
  final List<String> audioCodecs;
  const MuxProbeResult({
    required this.hasVideo,
    required this.hasAudio,
    this.duration,
    this.videoCodecs = const [],
    this.audioCodecs = const [],
  });
}

abstract class MuxEngine {
  /// 合并/导出到 [outputPath]，[container] 为 mp4 / mkv / m4a / flac。
  ///
  /// [inputPaths] 顺序与 native `pili_mux_create` 契约一致，原样透传：
  /// - 音画合并：`[videoPath, audioPath]`（视频在前、音频在后）；
  /// - 纯音频导出：`[videoPath]`（来源为含音频流的缓存文件）。
  /// 不得在此处重排或拆分参数，调用方 [LocalMuxService] 通过 `job.inputPaths` 提供。
  Future<void> mux({
    required List<String> inputPaths,
    required String outputPath,
    required String container, // mp4 / mkv / m4a / flac
    void Function(int writtenBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  });
  Future<MuxProbeResult> probe(String path);
}
