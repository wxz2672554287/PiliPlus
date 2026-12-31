import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';

/// 合并/导出任务类型。
enum MuxJobKind {
  /// 音视频合并（video.m4s + audio.m4s）。
  merge,

  /// 纯音频缓存导出（audioOnly：video.m4s 里实际是音频流）。
  audioExport;

  String get name => switch (this) {
    MuxJobKind.merge => 'merge',
    MuxJobKind.audioExport => 'audioExport',
  };

  static MuxJobKind fromName(String? value) =>
      value == 'audioExport' ? MuxJobKind.audioExport : MuxJobKind.merge;
}

/// 任务状态机：validating→queued→muxing→verifying→ready→publishing→done，
/// 旁路 failed/canceled/needsPermission。
enum MuxJobStatus {
  validating,
  queued,
  muxing,
  verifying,
  ready,
  publishing,
  done,
  failed,
  canceled,
  needsPermission;

  bool get isActive =>
      this == validating ||
      this == queued ||
      this == muxing ||
      this == verifying ||
      this == ready ||
      this == publishing;

  bool get isTerminal => this == done || this == failed || this == canceled;

  String get name => switch (this) {
    validating => 'validating',
    queued => 'queued',
    muxing => 'muxing',
    verifying => 'verifying',
    ready => 'ready',
    publishing => 'publishing',
    done => 'done',
    failed => 'failed',
    canceled => 'canceled',
    needsPermission => 'needsPermission',
  };

  static MuxJobStatus fromName(String? value) => switch (value) {
    'validating' => MuxJobStatus.validating,
    'queued' => MuxJobStatus.queued,
    'muxing' => MuxJobStatus.muxing,
    'verifying' => MuxJobStatus.verifying,
    'ready' => MuxJobStatus.ready,
    'publishing' => MuxJobStatus.publishing,
    'done' => MuxJobStatus.done,
    'failed' => MuxJobStatus.failed,
    'canceled' => MuxJobStatus.canceled,
    'needsPermission' => MuxJobStatus.needsPermission,
    _ => MuxJobStatus.failed,
  };
}

/// 容器策略：自动推荐 / 尽量 MP4 / 尽量 MKV。
enum MuxContainerStrategy {
  auto,
  preferMp4,
  preferMkv;

  String get name => switch (this) {
    auto => 'auto',
    preferMp4 => 'preferMp4',
    preferMkv => 'preferMkv',
  };

  String get label => switch (this) {
    auto => '自动推荐',
    preferMp4 => '尽量 MP4',
    preferMkv => '尽量 MKV',
  };

  static MuxContainerStrategy fromName(String? value) => switch (value) {
    'preferMp4' => MuxContainerStrategy.preferMp4,
    'preferMkv' => MuxContainerStrategy.preferMkv,
    _ => MuxContainerStrategy.auto,
  };
}

/// 重名处理策略。
enum MuxConflictPolicy {
  rename,
  skip,
  overwrite;

  String get label => switch (this) {
    rename => '自动重命名 (2)',
    skip => '跳过',
    overwrite => '覆盖（需确认）',
  };

  static MuxConflictPolicy fromName(String? value) => switch (value) {
    'skip' => MuxConflictPolicy.skip,
    'overwrite' => MuxConflictPolicy.overwrite,
    _ => MuxConflictPolicy.rename,
  };
}

/// 64MiB 安全余量（暂存成品 + 发布副本 + 64MiB = 峰值占用）。
const int kMuxSafetyMarginBytes = 64 * 1024 * 1024;

/// 超过该峰值占用需要二次确认。
const int kMuxLargePeakBytes = 8 * 1024 * 1024 * 1024;

/// 超过该数量需要二次确认。
const int kMuxLargeCount = 50;

/// 合并资格判定所需的纯数据（不接触文件系统，便于矩阵单测）。
class MuxEntryFacts {
  final bool isCompleted;
  final int mediaType;
  final bool audioOnly;
  final bool hasDashAudio;
  final bool videoExists;
  final bool audioExists;
  final int videoSize;
  final int audioSize;

  const MuxEntryFacts({
    required this.isCompleted,
    required this.mediaType,
    required this.audioOnly,
    required this.hasDashAudio,
    required this.videoExists,
    required this.audioExists,
    required this.videoSize,
    required this.audioSize,
  });

  /// 由 entry 的元数据构造，文件存在性与大小由调用方探测后传入。
  factory MuxEntryFacts.fromEntry(
    BiliDownloadEntryInfo entry, {
    required bool videoExists,
    required bool audioExists,
    required int videoSize,
    required int audioSize,
  }) => MuxEntryFacts(
    isCompleted: entry.isCompleted,
    mediaType: entry.mediaType,
    audioOnly: entry.audioOnly,
    hasDashAudio: entry.hasDashAudio,
    videoExists: videoExists,
    audioExists: audioExists,
    videoSize: videoSize,
    audioSize: audioSize,
  );
}

/// 不可合并/不可导出的原因（含用户可读文案）。
enum MuxIneligibleReason {
  notCompleted('尚未缓存完成'),
  unsupportedType('不支持的缓存类型'),
  typeTagMissing('缺少缓存画质目录信息'),
  type1SingleFile('已是单文件 MP4，无需合并'),
  audioOnly('纯音频缓存，不改音画合并，可单独导出音频'),
  notAudioOnly('非纯音频缓存'),
  noDashAudio('没有独立音轨，仅视频轨不冒充音画合并'),
  videoMissing('缺少视频分片，请重新缓存（不会联网重拉）'),
  videoEmpty('视频分片为空，请重新缓存（不会联网重拉）'),
  audioMissing('缺少音频分片，请重新缓存（不会联网重拉）'),
  audioEmpty('音频分片为空，请重新缓存（不会联网重拉）');

  final String message;
  const MuxIneligibleReason(this.message);
}

/// 合并资格：mergeBlock 为空表示可合并；audioBlock 为空表示可导出音频。
class MuxEligibility {
  final MuxIneligibleReason? mergeBlock;
  final MuxIneligibleReason? audioBlock;

  const MuxEligibility({this.mergeBlock, this.audioBlock});

  bool get canMerge => mergeBlock == null;
  bool get canExportAudio => audioBlock == null;
  bool get eligible => canMerge || canExportAudio;
}

/// 纯函数：是否可进行音画合并。
/// isCompleted && mediaType==2 && !audioOnly && hasDashAudio && video.m4s/audio.m4s 存在非空。
bool canMerge(MuxEntryFacts facts) =>
    facts.isCompleted &&
    facts.mediaType == 2 &&
    !facts.audioOnly &&
    facts.hasDashAudio &&
    facts.videoExists &&
    facts.audioExists &&
    facts.videoSize > 0 &&
    facts.audioSize > 0;

/// 纯函数：资格与不可行原因。
MuxEligibility evaluateMuxEligibility(MuxEntryFacts facts) {
  MuxIneligibleReason? mergeBlock;
  MuxIneligibleReason? audioBlock;

  if (!facts.isCompleted) {
    mergeBlock = MuxIneligibleReason.notCompleted;
    audioBlock = MuxIneligibleReason.notCompleted;
  } else if (facts.audioOnly) {
    mergeBlock = MuxIneligibleReason.audioOnly;
    if (facts.mediaType != 2) {
      audioBlock = MuxIneligibleReason.unsupportedType;
    } else if (!facts.videoExists || facts.videoSize <= 0) {
      audioBlock = facts.videoExists
          ? MuxIneligibleReason.audioEmpty
          : MuxIneligibleReason.audioMissing;
    }
  } else if (facts.mediaType == 1) {
    mergeBlock = MuxIneligibleReason.type1SingleFile;
    audioBlock = MuxIneligibleReason.type1SingleFile;
  } else if (facts.mediaType != 2) {
    mergeBlock = MuxIneligibleReason.unsupportedType;
    audioBlock = MuxIneligibleReason.unsupportedType;
  } else {
    audioBlock = MuxIneligibleReason.notAudioOnly;
    if (!facts.hasDashAudio) {
      mergeBlock = MuxIneligibleReason.noDashAudio;
    } else if (!facts.videoExists) {
      mergeBlock = MuxIneligibleReason.videoMissing;
    } else if (facts.videoSize <= 0) {
      mergeBlock = MuxIneligibleReason.videoEmpty;
    } else if (!facts.audioExists) {
      mergeBlock = MuxIneligibleReason.audioMissing;
    } else if (facts.audioSize <= 0) {
      mergeBlock = MuxIneligibleReason.audioEmpty;
    }
  }

  // canMerge 与 evaluate 必须保持一致：若纯函数不通过但上面没定位原因，补一个。
  if (mergeBlock == null && !canMerge(facts)) {
    mergeBlock = MuxIneligibleReason.noDashAudio;
  }
  return MuxEligibility(mergeBlock: mergeBlock, audioBlock: audioBlock);
}

/// 预检条目：可执行（kind 非空）或跳过（kind 为空并带原因）。
class MuxPreflightItem {
  final BiliDownloadEntryInfo entry;
  final MuxJobKind? kind;
  final MuxEntryFacts facts;
  final MuxIneligibleReason? reason;
  final String entryKey;
  final String baseName;
  final String? videoPath;
  final String? audioPath;
  final int sourceBytes;
  final int videoSize;
  final int audioSize;
  final int videoMtimeMs;
  final int audioMtimeMs;

  const MuxPreflightItem({
    required this.entry,
    required this.kind,
    required this.facts,
    required this.reason,
    required this.entryKey,
    required this.baseName,
    required this.videoPath,
    required this.audioPath,
    required this.sourceBytes,
    this.videoSize = 0,
    this.audioSize = 0,
    this.videoMtimeMs = 0,
    this.audioMtimeMs = 0,
  });

  bool get skipped => kind == null;
  String get title => baseName.isNotEmpty ? baseName : entry.title;
}

/// 一次批量选择的预检结果。
class MuxPreflightPlan {
  final List<MuxPreflightItem> items;

  const MuxPreflightPlan({required this.items});

  Iterable<MuxPreflightItem> get mergeItems =>
      items.where((e) => e.kind == MuxJobKind.merge);
  Iterable<MuxPreflightItem> get audioItems =>
      items.where((e) => e.kind == MuxJobKind.audioExport);
  Iterable<MuxPreflightItem> get eligibleItems =>
      items.where((e) => !e.skipped);
  Iterable<MuxPreflightItem> get skippedItems => items.where((e) => e.skipped);

  int get mergeCount => mergeItems.length;
  int get audioCount => audioItems.length;
  int get eligibleCount => mergeCount + audioCount;
  int get skippedCount => skippedItems.length;
  int get totalCount => items.length;

  /// 源总大小（仅可执行项的源分片）。
  int get sourceBytes =>
      eligibleItems.fold(0, (sum, item) => sum + item.sourceBytes);

  /// 预计成品大小（流复制不转码，取源分片大小之和）。
  int get estimatedOutputBytes => sourceBytes;

  /// 峰值占用 = 暂存成品 + 发布副本 + 64MiB。
  int get peakBytes => estimatedOutputBytes * 2 + kMuxSafetyMarginBytes;

  bool get needsLargeConfirm =>
      totalCount > kMuxLargeCount || peakBytes >= kMuxLargePeakBytes;
}

/// 空间预检结果。
class MuxSpaceReport {
  final int estimatedOutputBytes;
  final int stagingRequiredBytes;
  final int targetRequiredBytes;
  final int peakBytes;
  final int? stagingFreeBytes;
  final int? targetFreeBytes;
  final bool sameVolume;
  final bool ok;
  final String? message;

  const MuxSpaceReport({
    required this.estimatedOutputBytes,
    required this.stagingRequiredBytes,
    required this.targetRequiredBytes,
    required this.peakBytes,
    required this.stagingFreeBytes,
    required this.targetFreeBytes,
    required this.sameVolume,
    required this.ok,
    this.message,
  });
}

/// 纯函数：空间预检。暂存卷与目标卷同卷时需同时容纳暂存成品与发布副本（峰值）；
/// 不同卷时各自需要 成品 + 64MiB。可用空间未知（null）不阻塞，仅提示。
MuxSpaceReport assessMuxSpace({
  required int outputBytes,
  required int? stagingFreeBytes,
  required int? targetFreeBytes,
  required bool sameVolume,
}) {
  final peak = outputBytes * 2 + kMuxSafetyMarginBytes;
  final perVolume = outputBytes + kMuxSafetyMarginBytes;

  bool ok;
  String? message;
  if (sameVolume) {
    final candidates = [stagingFreeBytes, targetFreeBytes].whereType<int>();
    final free = candidates.isEmpty
        ? null
        : candidates.reduce((a, b) => a < b ? a : b);
    ok = free == null || free >= peak;
    if (!ok) {
      message = '存储空间不足：需要峰值空间 ${_fmtBytes(peak)}，当前可用 ${_fmtBytes(free)}';
    } else if (free == null) {
      message = '无法读取可用空间，已跳过空间预检';
    }
  } else {
    final stagingOk = stagingFreeBytes == null || stagingFreeBytes >= perVolume;
    final targetOk = targetFreeBytes == null || targetFreeBytes >= perVolume;
    ok = stagingOk && targetOk;
    if (!stagingOk) {
      message =
          '暂存空间不足：需要 ${_fmtBytes(perVolume)}，当前可用 ${_fmtBytes(stagingFreeBytes)}';
    } else if (!targetOk) {
      message =
          '目标空间不足：需要 ${_fmtBytes(perVolume)}，当前可用 ${_fmtBytes(targetFreeBytes)}';
    } else if (stagingFreeBytes == null || targetFreeBytes == null) {
      message = '部分卷可用空间未知，已跳过空间预检';
    }
  }
  return MuxSpaceReport(
    estimatedOutputBytes: outputBytes,
    stagingRequiredBytes: sameVolume ? peak : perVolume,
    targetRequiredBytes: sameVolume ? peak : perVolume,
    peakBytes: peak,
    stagingFreeBytes: stagingFreeBytes,
    targetFreeBytes: targetFreeBytes,
    sameVolume: sameVolume,
    ok: ok,
    message: message,
  );
}

String _fmtBytes(int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  double value = bytes.toDouble();
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  final digits = value >= 100 || unit == 0 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

/// 任务项：持久化到 mux/jobs.json。
class MuxJob {
  final String id;
  final String batchId;
  final String entryKey;
  final String entryDir;
  final String? typeTag;
  final String title;
  final String baseName;
  final MuxJobKind kind;

  /// 源路径（纯音频导出时 audioPath 为空，videoPath 指向含音频流的缓存文件）。
  final String? videoPath;
  final String? audioPath;
  final int videoSize;
  final int videoMtimeMs;
  final int audioSize;
  final int audioMtimeMs;

  final MuxContainerStrategy containerStrategy;
  final MuxConflictPolicy conflictPolicy;

  /// 源文件指纹（entryDir+typeTag+视频/音频大小与 mtime），用于去重与拒绝旧暂存。
  final String sourceFingerprint;

  /// 自动入队（缓存完成后自动合并）还是用户手动保存。
  final bool auto;

  /// 当前容器（mp4/mkv/m4a/flac），校验前可能为空。
  String? container;

  /// 暂存成品路径。
  String stagingPath;

  /// 保存目标描述（预检/任务面板展示）。
  String targetDescription;

  /// 用户选择的保存位置（json 持久化）；null 表示使用平台默认位置。
  Map<String, dynamic>? locationJson;

  MuxJobStatus status;
  double progress;

  /// 发布阶段进度（0..1），仅用于任务面板展示。
  double publishProgress;

  String? errorCode;
  String? errorMessage;
  int attempts;
  bool skipped;
  String? savedName;
  String? savedPath;

  final int createdAt;
  int updatedAt;
  int? startedAt;
  int? finishedAt;

  /// 运行期取消标记（不持久化）。
  bool cancelRequested = false;

  /// 曾经尝试过的容器（不持久化，重启后重置）。
  final List<String> triedContainers = [];

  /// 合并阶段失败过的容器（按尝试顺序持久化），用于明确提示已自动切换容器。
  final List<String> failedContainers = [];

  /// 是否实际触发过容器回退（至少开始尝试第二个容器）；持久化以便重启后仍提示。
  bool fallbackUsed = false;

  MuxJob({
    required this.id,
    required this.batchId,
    required this.entryKey,
    required this.entryDir,
    required this.typeTag,
    required this.title,
    required this.baseName,
    required this.kind,
    required this.videoPath,
    required this.audioPath,
    required this.videoSize,
    required this.videoMtimeMs,
    required this.audioSize,
    required this.audioMtimeMs,
    required this.containerStrategy,
    required this.conflictPolicy,
    required this.sourceFingerprint,
    required this.auto,
    this.container,
    this.stagingPath = '',
    this.targetDescription = '',
    this.locationJson,
    this.status = MuxJobStatus.validating,
    this.progress = 0,
    this.publishProgress = 0,
    this.errorCode,
    this.errorMessage,
    this.attempts = 0,
    this.skipped = false,
    this.savedName,
    this.savedPath,
    required this.createdAt,
    required this.updatedAt,
    this.startedAt,
    this.finishedAt,
  });

  bool get isActive => status.isActive;
  bool get isTerminal => status.isTerminal;

  List<String> get inputPaths =>
      kind == MuxJobKind.merge ? [videoPath!, audioPath!] : [videoPath!];

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'batchId': batchId,
    'entryKey': entryKey,
    'entryDir': entryDir,
    'typeTag': typeTag,
    'title': title,
    'baseName': baseName,
    'kind': kind.name,
    'videoPath': videoPath,
    'audioPath': audioPath,
    'videoSize': videoSize,
    'videoMtimeMs': videoMtimeMs,
    'audioSize': audioSize,
    'audioMtimeMs': audioMtimeMs,
    'containerStrategy': containerStrategy.name,
    'conflictPolicy': conflictPolicy.name,
    'sourceFingerprint': sourceFingerprint,
    'auto': auto,
    'container': container,
    'stagingPath': stagingPath,
    'targetDescription': targetDescription,
    'location': locationJson,
    'status': status.name,
    'progress': progress,
    'publishProgress': publishProgress,
    'errorCode': errorCode,
    'errorMessage': errorMessage,
    'attempts': attempts,
    'skipped': skipped,
    'failedContainers': failedContainers,
    'fallbackUsed': fallbackUsed,
    'savedName': savedName,
    'savedPath': savedPath,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
    'startedAt': startedAt,
    'finishedAt': finishedAt,
  };

  factory MuxJob.fromJson(Map<String, dynamic> json) {
    final job = MuxJob(
      id: json['id'] as String,
      batchId: json['batchId'] as String? ?? '',
      entryKey: json['entryKey'] as String,
      entryDir: json['entryDir'] as String,
      typeTag: json['typeTag'] as String?,
      title: json['title'] as String? ?? '',
      baseName: json['baseName'] as String? ?? '',
      kind: MuxJobKind.fromName(json['kind'] as String?),
      videoPath: json['videoPath'] as String?,
      audioPath: json['audioPath'] as String?,
      videoSize: json['videoSize'] as int? ?? 0,
      videoMtimeMs: json['videoMtimeMs'] as int? ?? 0,
      audioSize: json['audioSize'] as int? ?? 0,
      audioMtimeMs: json['audioMtimeMs'] as int? ?? 0,
      containerStrategy: MuxContainerStrategy.fromName(
        json['containerStrategy'] as String?,
      ),
      conflictPolicy: MuxConflictPolicy.fromName(
        json['conflictPolicy'] as String?,
      ),
      sourceFingerprint: json['sourceFingerprint'] as String? ?? '',
      auto: json['auto'] as bool? ?? false,
      container: json['container'] as String?,
      stagingPath: json['stagingPath'] as String? ?? '',
      targetDescription: json['targetDescription'] as String? ?? '',
      locationJson: (json['location'] as Map?)?.cast<String, dynamic>(),
      status: MuxJobStatus.fromName(json['status'] as String?),
      progress: (json['progress'] as num?)?.toDouble() ?? 0,
      publishProgress: (json['publishProgress'] as num?)?.toDouble() ?? 0,
      errorCode: json['errorCode'] as String?,
      errorMessage: json['errorMessage'] as String?,
      attempts: json['attempts'] as int? ?? 0,
      skipped: json['skipped'] as bool? ?? false,
      savedName: json['savedName'] as String?,
      savedPath: json['savedPath'] as String?,
      createdAt: json['createdAt'] as int? ?? 0,
      updatedAt: json['updatedAt'] as int? ?? 0,
      startedAt: json['startedAt'] as int?,
      finishedAt: json['finishedAt'] as int?,
    );
    job.failedContainers.addAll(
      (json['failedContainers'] as List?)?.whereType<String>() ?? const [],
    );
    job.fallbackUsed = json['fallbackUsed'] == true;
    return job;
  }
}

/// 批量记录：保存选择阶段被跳过的条目与失败/成功汇总。
class MuxBatchRecord {
  final String id;
  final int createdAt;
  final List<String> jobIds;
  final List<MuxSkippedEntry> skipped;

  const MuxBatchRecord({
    required this.id,
    required this.createdAt,
    required this.jobIds,
    required this.skipped,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'createdAt': createdAt,
    'jobIds': jobIds,
    'skipped': skipped.map((e) => e.toJson()).toList(),
  };

  factory MuxBatchRecord.fromJson(Map<String, dynamic> json) => MuxBatchRecord(
    id: json['id'] as String,
    createdAt: json['createdAt'] as int? ?? 0,
    jobIds: (json['jobIds'] as List?)?.whereType<String>().toList() ?? [],
    skipped:
        (json['skipped'] as List?)
            ?.map(
              (e) =>
                  MuxSkippedEntry.fromJson((e as Map).cast<String, dynamic>()),
            )
            .toList() ??
        [],
  );
}

class MuxSkippedEntry {
  final String title;
  final String reason;

  const MuxSkippedEntry({required this.title, required this.reason});

  Map<String, dynamic> toJson() => {'title': title, 'reason': reason};

  factory MuxSkippedEntry.fromJson(Map<String, dynamic> json) =>
      MuxSkippedEntry(
        title: json['title'] as String? ?? '',
        reason: json['reason'] as String? ?? '',
      );
}

/// 汇总统计（任务面板/底部任务条）。
class MuxTaskSummary {
  final int total;
  final int success;
  final int skipped;
  final int failed;
  final int running;
  final int waiting;
  final int needsPermission;

  /// 发生容器自动回退的任务数（含失败前已切换容器的任务）。
  final int fallbacks;

  const MuxTaskSummary({
    required this.total,
    required this.success,
    required this.skipped,
    required this.failed,
    required this.running,
    required this.waiting,
    required this.needsPermission,
    required this.fallbacks,
  });

  bool get allDone => total > 0 && success + skipped + failed == total;
  bool get hasActive => running > 0 || waiting > 0;
  bool get hasFailed => failed > 0;
}

/// 容器展示名（输出扩展名使用小写 `.mp4/.mkv/...`）。
String muxContainerLabel(String? container) {
  final text = (container ?? '').trim();
  if (text.isEmpty) return '未知';
  return text.toUpperCase();
}

/// 容器自动回退的友好提示；未发生回退时返回 null。
///
/// 保留“不静默更换”原则：无论 auto 推荐还是用户明确选择“尽量 MP4/尽量 MKV”，
/// 只要实际尝试了下一个容器，完成后必须在任务结果中明确告知原容器失败与最终容器。
String? muxFallbackNotice(MuxJob job) {
  if (!job.fallbackUsed || job.container == null || job.container!.isEmpty) {
    return null;
  }
  final from = job.failedContainers.isNotEmpty
      ? job.failedContainers.first
      : null;
  final to = muxContainerLabel(job.container);
  final ext = '.${job.container!.toLowerCase()}';
  final head = from == null
      ? '原选择容器合并失败'
      : '原选择的 ${muxContainerLabel(from)} 容器合并失败';
  return switch (job.status) {
    MuxJobStatus.done =>
      job.skipped
          ? '$head，已自动改用 $to 容器（同名文件已存在，已跳过）'
          : '$head，已自动改用 $to 容器并保存为 $ext',
    MuxJobStatus.failed => '$head，已自动改用 $to 容器，但仍失败',
    MuxJobStatus.canceled => '$head，已自动改用 $to 容器后已取消',
    MuxJobStatus.needsPermission => '$head，已自动改用 $to 容器，待保存为 $ext',
    MuxJobStatus.ready ||
    MuxJobStatus.publishing => '$head，已自动改用 $to 容器，待保存为 $ext',
    MuxJobStatus.muxing || MuxJobStatus.verifying => '$head，已自动改用 $to 容器处理中',
    MuxJobStatus.validating || MuxJobStatus.queued => '$head，已自动改用 $to 容器处理中',
  };
}

/// 任务条/任务面板共用的汇总文案；有容器回退时显式带上提示。
String muxTaskSummaryLine(MuxTaskSummary summary) {
  final base =
      '成功 ${summary.success} / 跳过 ${summary.skipped} / 失败 ${summary.failed}';
  if (summary.fallbacks <= 0) return base;
  return '$base · 容器回退 ${summary.fallbacks} 项';
}

/// 通用错误码到用户可读文案的兜底映射。
String muxErrorText(String? code, String? message) {
  if (message != null && message.isNotEmpty) return message;
  return switch (code) {
    'engineUnavailable' => '合并内核尚未就绪',
    'noEngine' => '合并内核尚未就绪',
    'sourceChanged' => '源分片已被修改，请重新合并',
    'sourceMissing' => '源分片缺失',
    'sourceEmpty' => '源分片为空',
    'verifyFailed' => '成品校验失败',
    'muxFailed' => '合并失败',
    'codec_unsupported' || 'codecUnsupported' => '编码格式不支持当前容器',
    'container_unsupported' || 'containerUnsupported' => '容器不受支持',
    'probeFailed' => '读取媒体信息失败',
    'insufficientSpace' => '存储空间不足',
    'targetNotWritable' => '保存目录不可写',
    'targetLocked' => '目标文件被占用',
    'permissionDenied' => '需要存储权限才能保存',
    'permissionPermanentlyDenied' => '存储权限已被永久拒绝，请到系统设置授予后重试',
    'safPermissionRevoked' => '目录授权已失效，请重新选择保存目录',
    'pickedAuthInvalid' => '保存目录授权已失效，请重新选择',
    'overwriteDenied' => '系统不允许覆盖同名文件，请改用自动重命名',
    'publishFailed' => '保存到目标位置失败',
    'missingName' => '缺少输出文件名',
    _ => '合并或保存失败',
  };
}
