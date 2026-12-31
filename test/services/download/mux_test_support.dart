import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/mux/local_mux_service.dart';
import 'package:PiliPlus/services/mux/mux_disk.dart';
import 'package:PiliPlus/services/mux/mux_engine.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:path/path.dart' as p;

/// 记录一次 engine.mux 调用。
class MuxMuxCall {
  final int index;
  final List<String> inputPaths;
  final String outputPath;
  final String container;

  const MuxMuxCall({
    required this.index,
    required this.inputPaths,
    required this.outputPath,
    required this.container,
  });
}

typedef MuxMuxHandler =
    Future<void> Function(
      MuxMuxCall call,
      void Function(int written, int total)? onProgress,
      bool Function()? isCancelled,
    );

class FakeMuxEngine implements MuxEngine {
  FakeMuxEngine({
    this.muxHandler,
    this.probeHandler,
    this.sourceVideoProbe,
    this.sourceAudioProbe,
    this.outputProbe,
    this.gate,
    this.onMuxStart,
    this.failContainers = const [],
    this.failCode = 'codec_unsupported',
  });

  MuxMuxHandler? muxHandler;
  Future<MuxProbeResult> Function(String path)? probeHandler;
  MuxProbeResult? sourceVideoProbe;
  MuxProbeResult? sourceAudioProbe;
  MuxProbeResult? outputProbe;

  Completer<void>? gate;
  void Function(MuxMuxCall call)? onMuxStart;
  final List<String> failContainers;
  String failCode;

  final List<MuxMuxCall> calls = [];
  final List<String> probePaths = [];
  int _active = 0;
  int maxConcurrent = 0;

  @override
  Future<void> mux({
    required List<String> inputPaths,
    required String outputPath,
    required String container,
    void Function(int written, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final call = MuxMuxCall(
      index: calls.length,
      inputPaths: List.of(inputPaths),
      outputPath: outputPath,
      container: container,
    );
    calls.add(call);
    _active++;
    if (_active > maxConcurrent) maxConcurrent = _active;
    onMuxStart?.call(call);
    try {
      if (muxHandler != null) {
        await muxHandler!(call, onProgress, isCancelled);
        return;
      }
      final wait = gate;
      if (wait != null) await wait.future;
      if (isCancelled?.call() == true) {
        throw const MuxException('cancelled', '已取消');
      }
      if (failContainers.contains(container)) {
        throw MuxException(failCode, '容器不支持：$container');
      }
      const total = 4096;
      for (var i = 1; i <= 4; i++) {
        if (isCancelled?.call() == true) {
          throw const MuxException('cancelled', '已取消');
        }
        onProgress?.call(total * i ~/ 4, total);
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      final content = StringBuffer('muxed:$container:');
      for (final path in inputPaths) {
        final file = File(path);
        content.write(file.existsSync() ? file.lengthSync() : -1);
        content.write(',');
      }
      await File(outputPath).writeAsString(content.toString(), flush: true);
      onProgress?.call(total, total);
    } finally {
      _active--;
    }
  }

  @override
  Future<MuxProbeResult> probe(String path) async {
    probePaths.add(path);
    if (probeHandler != null) return probeHandler!(path);
    if (path.contains('audio.m4s')) {
      return sourceAudioProbe ??
          const MuxProbeResult(
            hasVideo: false,
            hasAudio: true,
            audioCodecs: ['aac'],
          );
    }
    if (path.contains('video.m4s')) {
      return sourceVideoProbe ??
          const MuxProbeResult(
            hasVideo: true,
            hasAudio: false,
            videoCodecs: ['avc1'],
            audioCodecs: ['aac'],
          );
    }
    return outputProbe ??
        const MuxProbeResult(
          hasVideo: true,
          hasAudio: true,
          duration: Duration(seconds: 1),
        );
  }
}

const int kTestHugeDisk = 100 * 1024 * 1024 * 1024;

/// 创建缓存条目，entryDir 即 entryDirPath。
BiliDownloadEntryInfo makeEntry({
  required String entryDir,
  String title = '测试视频',
  String? typeTag = '80',
  bool isCompleted = true,
  int mediaType = 2,
  bool audioOnly = false,
  bool hasDashAudio = true,
  int avid = 12345,
  int cid = 67890,
  String? part,
}) {
  Directory(entryDir).createSync(recursive: true);
  final abs = Directory(entryDir).absolute.path;
  final entry = BiliDownloadEntryInfo(
    mediaType: mediaType,
    hasDashAudio: hasDashAudio,
    audioOnly: audioOnly,
    isCompleted: isCompleted,
    totalBytes: 0,
    downloadedBytes: 0,
    title: title,
    typeTag: typeTag,
    cover: '',
    preferedVideoQuality: 80,
    preferedAudioQuality: 30280,
    qualityPithyDescription: '1080P',
    guessedTotalBytes: 0,
    totalTimeMilli: 60000,
    danmakuCount: 0,
    avid: avid,
    bvid: 'BV1test',
    pageData: PageInfo(
      cid: cid,
      page: 1,
      hasAlias: false,
      tid: 0,
      part: part,
    ),
  );
  entry
    ..entryDirPath = abs
    ..pageDirPath = p.dirname(abs);
  return entry;
}

String videoPathOf(BiliDownloadEntryInfo entry) =>
    p.join(entry.entryDirPath, entry.typeTag!, 'video.m4s');

String audioPathOf(BiliDownloadEntryInfo entry) =>
    p.join(entry.entryDirPath, entry.typeTag!, 'audio.m4s');

/// 写入源分片（默认非空）；createAudio=false 模拟音频缺失。
void writeSource(
  BiliDownloadEntryInfo entry, {
  List<int>? video,
  List<int>? audio,
  bool createVideo = true,
  bool createAudio = true,
}) {
  final dir = Directory(p.join(entry.entryDirPath, entry.typeTag!));
  dir.createSync(recursive: true);
  if (createVideo) {
    File(
      p.join(dir.path, 'video.m4s'),
    ).writeAsBytesSync(video ?? List<int>.filled(100, 0x41));
  }
  if (createAudio) {
    File(
      p.join(dir.path, 'audio.m4s'),
    ).writeAsBytesSync(audio ?? List<int>.filled(50, 0x42));
  }
}

/// 写入 entry.json。
void writeEntryJson(BiliDownloadEntryInfo entry) {
  File(
    p.join(entry.entryDirPath, 'entry.json'),
  ).writeAsStringSync(jsonEncode(entry.toJson()));
}

DartDirectorySaver makeDartSaver(
  String targetDir, {
  DiskSpaceProbe? diskProbe,
  Future<String?> Function()? pickDirectoryPath,
  Future<void> Function(File source, String destination)? renameFile,
  String defaultDescription = '下载/PiliPlus',
}) {
  return DartDirectorySaver(
    platformName: 'windows',
    defaultDirectoryPath: () async => targetDir,
    defaultDescription: defaultDescription,
    pickDirectoryPath: pickDirectoryPath ?? () async => null,
    diskProbe:
        diskProbe ?? const StaticDiskSpaceProbe(fallback: kTestHugeDisk),
    renameFile: renameFile,
  );
}

LocalMuxService makeService({
  required String baseDir,
  required MuxEngine engine,
  required MuxSaver saver,
  int diskFreeBytes = kTestHugeDisk,
}) {
  return LocalMuxService(
    baseDir: baseDir,
    engine: engine,
    saver: saver,
    diskProbe: StaticDiskSpaceProbe(fallback: diskFreeBytes),
  );
}
