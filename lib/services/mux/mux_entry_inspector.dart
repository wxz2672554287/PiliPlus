import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_naming.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// 某条缓存的分片探测结果（大小/mtime/存在性/指纹/资格）。
class MuxSourceInfo {
  final String entryDir;
  final String? typeTag;
  final String? videoPath;
  final String? audioPath;
  final int videoSize;
  final int audioSize;
  final int videoMtimeMs;
  final int audioMtimeMs;
  final MuxEntryFacts facts;
  final MuxEligibility eligibility;

  /// entryDir + typeTag + 源文件大小/mtime 的 sha1 指纹。
  final String entryKey;

  const MuxSourceInfo({
    required this.entryDir,
    required this.typeTag,
    required this.videoPath,
    required this.audioPath,
    required this.videoSize,
    required this.audioSize,
    required this.videoMtimeMs,
    required this.audioMtimeMs,
    required this.facts,
    required this.eligibility,
    required this.entryKey,
  });
}

/// 生成源指纹（纯函数）。
String computeMuxFingerprint({
  required String entryDir,
  required String? typeTag,
  required int videoSize,
  required int videoMtimeMs,
  required int audioSize,
  required int audioMtimeMs,
}) {
  final raw =
      '$entryDir|${typeTag ?? ''}|v:$videoSize:$videoMtimeMs|a:$audioSize:$audioMtimeMs';
  return sha1.convert(raw.codeUnits).toString();
}

({bool exists, int size, int mtimeMs}) _statSync(String? path) {
  if (path == null) return (exists: false, size: 0, mtimeMs: 0);
  try {
    final stat = File(path).statSync();
    if (stat.type == FileSystemEntityType.notFound) {
      return (exists: false, size: 0, mtimeMs: 0);
    }
    return (
      exists: true,
      size: stat.size,
      mtimeMs: stat.modified.millisecondsSinceEpoch,
    );
  } catch (_) {
    return (exists: false, size: 0, mtimeMs: 0);
  }
}

Future<({bool exists, int size, int mtimeMs})> _statAsync(String? path) async {
  if (path == null) return (exists: false, size: 0, mtimeMs: 0);
  try {
    final stat = await File(path).stat();
    if (stat.type == FileSystemEntityType.notFound) {
      return (exists: false, size: 0, mtimeMs: 0);
    }
    return (
      exists: true,
      size: stat.size,
      mtimeMs: stat.modified.millisecondsSinceEpoch,
    );
  } catch (_) {
    return (exists: false, size: 0, mtimeMs: 0);
  }
}

MuxSourceInfo _assemble(
  BiliDownloadEntryInfo entry, {
  required String entryDir,
  required String? typeTag,
  required String? videoPath,
  required String? audioPath,
  required bool videoExists,
  required int videoSize,
  required int videoMtimeMs,
  required bool audioExists,
  required int audioSize,
  required int audioMtimeMs,
  required ({bool exists, int size, int mtimeMs})? type1Stat,
}) {
  // Type1 单文件 0.mp4 无需合并（eligibility 按 mediaType==1 给出原因）。
  if (entry.mediaType == 1) {
    final key = computeMuxFingerprint(
      entryDir: entryDir,
      typeTag: typeTag,
      videoSize: type1Stat?.size ?? 0,
      videoMtimeMs: type1Stat?.mtimeMs ?? 0,
      audioSize: 0,
      audioMtimeMs: 0,
    );
    final effectiveFacts = MuxEntryFacts(
      isCompleted: entry.isCompleted,
      mediaType: entry.mediaType,
      audioOnly: entry.audioOnly,
      hasDashAudio: entry.hasDashAudio,
      videoExists: false,
      audioExists: false,
      videoSize: 0,
      audioSize: 0,
    );
    return MuxSourceInfo(
      entryDir: entryDir,
      typeTag: typeTag,
      videoPath: null,
      audioPath: null,
      videoSize: 0,
      audioSize: 0,
      videoMtimeMs: 0,
      audioMtimeMs: 0,
      facts: effectiveFacts,
      eligibility: evaluateMuxEligibility(effectiveFacts),
      entryKey: key,
    );
  }

  final key = computeMuxFingerprint(
    entryDir: entryDir,
    typeTag: typeTag,
    videoSize: videoSize,
    videoMtimeMs: videoMtimeMs,
    audioSize: audioSize,
    audioMtimeMs: audioMtimeMs,
  );
  final facts = MuxEntryFacts.fromEntry(
    entry,
    videoExists: videoExists,
    audioExists: audioExists,
    videoSize: videoSize,
    audioSize: audioSize,
  );
  var eligibility = evaluateMuxEligibility(facts);
  final missingTypeTag =
      entry.mediaType == 2 && (typeTag == null || typeTag.isEmpty);
  if (missingTypeTag) {
    eligibility = const MuxEligibility(
      mergeBlock: MuxIneligibleReason.typeTagMissing,
      audioBlock: MuxIneligibleReason.typeTagMissing,
    );
  }
  // 正常音画合并只应引用存在的 video/audio 分片。
  return MuxSourceInfo(
    entryDir: entryDir,
    typeTag: typeTag,
    videoPath: videoPath,
    audioPath: audioPath,
    videoSize: videoSize,
    audioSize: audioSize,
    videoMtimeMs: videoMtimeMs,
    audioMtimeMs: audioMtimeMs,
    facts: facts,
    eligibility: eligibility,
    entryKey: key,
  );
}

/// 异步探测缓存条目。
Future<MuxSourceInfo> inspectMuxEntry(BiliDownloadEntryInfo entry) async {
  final entryDir = entry.entryDirPath;
  final typeTag = entry.typeTag;
  final hasTypeTag = typeTag != null && typeTag.isNotEmpty;
  final videoPath = hasTypeTag ? p.join(entryDir, typeTag, 'video.m4s') : null;
  final audioPath = hasTypeTag ? p.join(entryDir, typeTag, 'audio.m4s') : null;
  if (entry.mediaType == 1) {
    final type1Path = hasTypeTag ? p.join(entryDir, typeTag, '0.mp4') : null;
    final st = await _statAsync(type1Path);
    return _assemble(
      entry,
      entryDir: entryDir,
      typeTag: typeTag,
      videoPath: null,
      audioPath: null,
      videoExists: false,
      videoSize: 0,
      videoMtimeMs: 0,
      audioExists: false,
      audioSize: 0,
      audioMtimeMs: 0,
      type1Stat: st,
    );
  }
  final v = await _statAsync(videoPath);
  final a = await _statAsync(audioPath);
  return _assemble(
    entry,
    entryDir: entryDir,
    typeTag: typeTag,
    videoPath: videoPath,
    audioPath: audioPath,
    videoExists: v.exists,
    videoSize: v.size,
    videoMtimeMs: v.mtimeMs,
    audioExists: a.exists,
    audioSize: a.size,
    audioMtimeMs: a.mtimeMs,
    type1Stat: null,
  );
}

/// 同步探测（用于菜单/徽标的同步决策，文件 stat 开销很小）。
MuxSourceInfo inspectMuxEntrySync(BiliDownloadEntryInfo entry) {
  final entryDir = entry.entryDirPath;
  final typeTag = entry.typeTag;
  final hasTypeTag = typeTag != null && typeTag.isNotEmpty;
  final videoPath = hasTypeTag ? p.join(entryDir, typeTag, 'video.m4s') : null;
  final audioPath = hasTypeTag ? p.join(entryDir, typeTag, 'audio.m4s') : null;
  if (entry.mediaType == 1) {
    final type1Path = hasTypeTag ? p.join(entryDir, typeTag, '0.mp4') : null;
    final st = _statSync(type1Path);
    return _assemble(
      entry,
      entryDir: entryDir,
      typeTag: typeTag,
      videoPath: null,
      audioPath: null,
      videoExists: false,
      videoSize: 0,
      videoMtimeMs: 0,
      audioExists: false,
      audioSize: 0,
      audioMtimeMs: 0,
      type1Stat: st,
    );
  }
  final v = _statSync(videoPath);
  final a = _statSync(audioPath);
  return _assemble(
    entry,
    entryDir: entryDir,
    typeTag: typeTag,
    videoPath: videoPath,
    audioPath: audioPath,
    videoExists: v.exists,
    videoSize: v.size,
    videoMtimeMs: v.mtimeMs,
    audioExists: a.exists,
    audioSize: a.size,
    audioMtimeMs: a.mtimeMs,
    type1Stat: null,
  );
}

/// 构造预检条目。
MuxPreflightItem buildMuxPreflightItem(
  BiliDownloadEntryInfo entry,
  MuxSourceInfo info,
) {
  final baseName = MuxNaming.buildBaseName(entry);
  MuxJobKind? kind;
  MuxIneligibleReason? reason;
  if (info.eligibility.canMerge) {
    kind = MuxJobKind.merge;
  } else if (info.eligibility.canExportAudio) {
    kind = MuxJobKind.audioExport;
  } else {
    reason =
        info.eligibility.mergeBlock ?? info.eligibility.audioBlock;
  }
  final sourceBytes = switch (kind) {
    MuxJobKind.merge => info.videoSize + info.audioSize,
    MuxJobKind.audioExport => info.videoSize,
    null => 0,
  };
  return MuxPreflightItem(
    entry: entry,
    kind: kind,
    facts: info.facts,
    reason: reason,
    entryKey: info.entryKey,
    baseName: baseName,
    videoPath: kind == null ? null : info.videoPath,
    audioPath: kind == MuxJobKind.merge ? info.audioPath : null,
    sourceBytes: sourceBytes,
    videoMtimeMs: info.videoMtimeMs,
    audioMtimeMs: info.audioMtimeMs,
    videoSize: info.videoSize,
    audioSize: info.audioSize,
  );
}
