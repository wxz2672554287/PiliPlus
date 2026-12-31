import 'package:PiliPlus/services/mux/mux_engine.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';

/// 容器推荐策略（纯函数，便于单测）。
/// - auto：AAC/EAC3 等音频 + AVC/HEVC/AV1 视频 → MP4；FLAC 音轨或未知视频编码 → MKV；
///   纯音频 → FLAC 输出 flac，其它输出 m4a。
/// - preferMp4 / preferMkv：优先指定容器，失败时由任务服务回退另一容器。
List<String> planMuxContainers({
  required MuxContainerStrategy strategy,
  required MuxJobKind kind,
  MuxProbeResult? videoProbe,
  MuxProbeResult? audioProbe,
}) {
  bool hasCodec(MuxProbeResult? probe, String needle) {
    if (probe == null) return false;
    return probe.audioCodecs.any((c) => c.toLowerCase().contains(needle)) ||
        probe.videoCodecs.any((c) => c.toLowerCase().contains(needle));
  }

  if (kind == MuxJobKind.audioExport) {
    // audioOnly 缓存的内容实际在 video.m4s 中，优先看 videoProbe 的音频编码。
    final codecs = <String>[
      ...?videoProbe?.audioCodecs,
      ...?audioProbe?.audioCodecs,
    ].map((e) => e.toLowerCase()).toList();
    final isFlac = codecs.any((c) => c.contains('flac'));
    return isFlac ? const ['flac'] : const ['m4a'];
  }

  final audioIsFlac = hasCodec(audioProbe, 'flac');
  final videoCodecs = <String>[
    ...?videoProbe?.videoCodecs,
  ].map((e) => e.toLowerCase()).toList();
  const mp4FriendlyVideo = {
    'avc',
    'avc1',
    'h264',
    'hev1',
    'hvc1',
    'hevc',
    'h265',
    'av1',
    'av01',
  };
  final videoUnknownOrUnfriendly =
      videoCodecs.isNotEmpty &&
      videoCodecs.any(
        (c) => !mp4FriendlyVideo.any((allowed) => c.contains(allowed)),
      );

  switch (strategy) {
    case MuxContainerStrategy.preferMp4:
      return const ['mp4', 'mkv'];
    case MuxContainerStrategy.preferMkv:
      return const ['mkv', 'mp4'];
    case MuxContainerStrategy.auto:
      if (audioIsFlac || videoUnknownOrUnfriendly) {
        return const ['mkv', 'mp4'];
      }
      return const ['mp4', 'mkv'];
  }
}
