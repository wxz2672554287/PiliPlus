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
  const MuxProbeResult({required this.hasVideo, required this.hasAudio, this.duration, this.videoCodecs = const [], this.audioCodecs = const []});
}

abstract class MuxEngine {
  Future<void> mux({
    required List<String> inputPaths,
    required String outputPath,
    required String container, // mp4 / mkv / m4a / flac
    void Function(int writtenBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  });
  Future<MuxProbeResult> probe(String path);
}
