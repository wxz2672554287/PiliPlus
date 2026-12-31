import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/download_service.dart';
import 'package:PiliPlus/services/mux/mux_container_planner.dart';
import 'package:PiliPlus/services/mux/mux_disk.dart';
import 'package:PiliPlus/services/mux/mux_engine.dart';
import 'package:PiliPlus/services/mux/mux_entry_inspector.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart' show kDebugMode, debugPrint;
import 'package:get/get.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

/// 注入内核的工厂钩子：mux-core 合并后由集成方设置（或直接给 LocalMuxService 传 engine）。
MuxEngine? Function()? muxEngineFactory;

/// 预检综合评估：空间 + 目标位置可用性 + 权限状态。
class MuxPreflightAssessment {
  final MuxSpaceReport space;
  final MuxLocationProbe target;
  final MuxPermissionState permission;
  final String? errorCode;
  final String? errorMessage;

  const MuxPreflightAssessment({
    required this.space,
    required this.target,
    required this.permission,
    this.errorCode,
    this.errorMessage,
  });

  bool get ok => errorCode == null && space.ok;
}

/// 批量入队结果。
class MuxEnqueueResult {
  final bool ok;
  final String? errorCode;
  final String? errorMessage;
  final String? batchId;
  final List<MuxJob> enqueued;
  final List<MuxJob> deduped;
  final List<MuxPreflightItem> skipped;
  final MuxSpaceReport? space;

  const MuxEnqueueResult({
    required this.ok,
    this.errorCode,
    this.errorMessage,
    this.batchId,
    this.enqueued = const [],
    this.deduped = const [],
    this.skipped = const [],
    this.space,
  });

  bool get hasWork => enqueued.isNotEmpty;
}

/// 本地合并任务服务：持久队列 mux/jobs.json，单并发，状态机
/// validating→queued→muxing→verifying→ready→publishing→done，
/// 旁路 failed/canceled/needsPermission。
class LocalMuxService extends GetxService {
  static const String jobsDirName = 'mux';
  static const String jobsFileName = 'jobs.json';

  /// 可通过构造注入；mux-core 合并后也可以设置全局 muxEngineFactory。
  final MuxEngine? engine;
  final MuxSaver saver;
  final String baseDir;
  final DiskSpaceProbe diskProbe;

  final RxList<MuxJob> jobs = <MuxJob>[].obs;
  final List<MuxBatchRecord> batches = [];

  /// UI 监听版本号（任务字段为可变对象，变更后递增以触发刷新）。
  final RxInt revision = 0.obs;

  DownloadService? _downloadService;
  Future<void>? _startFuture;
  bool _started = false;
  bool _pumping = false;
  final Map<String, Completer<void>> _settled = {};
  final Set<String> _usedBatchIds = {};
  MuxSaveLocation? _defaultLocation;
  MuxSaveLocation? _lastLocation;
  Future<void> _persistTail = Future<void>.value();
  static const _uuid = Uuid();

  LocalMuxService({
    required this.baseDir,
    required this.saver,
    this.engine,
    DiskSpaceProbe? diskProbe,
  }) : diskProbe = diskProbe ?? const PlatformDiskSpaceProbe();

  static LocalMuxService? get maybe =>
      Get.isRegistered<LocalMuxService>() ? Get.find<LocalMuxService>() : null;

  @override
  void onInit() {
    super.onInit();
    unawaited(start());
  }

  String get _jobsFilePath => p.join(baseDir, jobsFileName);
  String get _stagingRoot => p.join(baseDir, 'staging');

  // ---------------------------------------------------------------------------
  // 初始化与持久化 / 重启恢复
  // ---------------------------------------------------------------------------

  Future<void> start() => _startFuture ??= _load();

  Future<void> _load() async {
    try {
      await Directory(baseDir).create(recursive: true);
    } catch (e) {
      if (kDebugMode) debugPrint('mux init dir error: $e');
    }
    final file = File(_jobsFilePath);
    if (await file.exists()) {
      try {
        final raw = jsonDecode(await file.readAsString());
        if (raw is Map) {
          final jobList = raw['jobs'];
          if (jobList is List) {
            jobs.assignAll(
              jobList
                  .whereType<Map>()
                  .map((e) => MuxJob.fromJson(e.cast<String, dynamic>()))
                  .toList(),
            );
          }
          final batchList = raw['batches'];
          if (batchList is List) {
            batches.addAll(
              batchList.whereType<Map>().map(
                (e) => MuxBatchRecord.fromJson(e.cast<String, dynamic>()),
              ),
            );
          }
        }
      } catch (e) {
        if (kDebugMode) debugPrint('mux jobs.json corrupt: $e');
        jobs.clear();
        batches.clear();
      }
    }
    for (final job in jobs) {
      job.cancelRequested = false;
      job.triedContainers.clear();
      _usedBatchIds.add(job.batchId);
    }
    for (final batch in batches) {
      _usedBatchIds.add(batch.id);
    }
    _restoreLastLocation();

    // 重启恢复：运行中状态回到安全起点；ready 校验暂存与源指纹；publishing 回到 ready。
    var changed = false;
    for (final job in jobs) {
      switch (job.status) {
        case MuxJobStatus.validating:
        case MuxJobStatus.queued:
          job.status = MuxJobStatus.queued;
          changed = true;
        case MuxJobStatus.muxing:
        case MuxJobStatus.verifying:
          await _deleteOwnStaging(job);
          job.status = MuxJobStatus.queued;
          job.progress = 0;
          job.publishProgress = 0;
          changed = true;
        case MuxJobStatus.publishing:
          if (await _stagingUsable(job)) {
            job.status = MuxJobStatus.ready;
            job.publishProgress = 0;
          } else {
            await _deleteOwnStaging(job);
            job.status = MuxJobStatus.queued;
            job.progress = 0;
          }
          changed = true;
        case MuxJobStatus.ready:
          if (!await _stagingUsable(job)) {
            await _deleteOwnStaging(job);
            job.status = MuxJobStatus.failed;
            job.errorCode = 'verifyFailed';
            job.errorMessage = '上次合并的暂存成品已丢失或源分片已变化，请重试重新合并';
            job.finishedAt = _now();
            changed = true;
          }
        case MuxJobStatus.done:
        case MuxJobStatus.failed:
        case MuxJobStatus.canceled:
        case MuxJobStatus.needsPermission:
          break;
      }
      job.updatedAt = _now();
    }
    _started = true;
    _notify();
    if (changed) await _persist();
    if (jobs.any(
      (j) => j.status == MuxJobStatus.queued || j.status == MuxJobStatus.ready,
    )) {
      unawaited(_pump());
    }
  }

  void _restoreLastLocation() {
    for (final job in jobs.reversed) {
      final loc = job.locationJson;
      if (loc != null) {
        try {
          _lastLocation = MuxSaveLocation.fromJson(loc);
          return;
        } catch (_) {}
      }
    }
  }

  Future<void> _persist() {
    final next = _persistTail.then((_) => _writeSnapshot());
    _persistTail = next.catchError((_) {});
    return next;
  }

  Future<void> _writeSnapshot() async {
    try {
      final dir = Directory(baseDir);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      // 限制历史大小：保留全部非完成项与最近 100 个完成项。
      final keep = <MuxJob>[];
      final done = <MuxJob>[];
      for (final job in jobs) {
        if (job.status == MuxJobStatus.done) {
          done.add(job);
        } else {
          keep.add(job);
        }
      }
      if (done.length > 100) {
        done.removeRange(0, done.length - 100);
      }
      final snapshot = {
        'version': 1,
        'jobs': [...keep, ...done].map((e) => e.toJson()).toList(),
        'batches': batches.length > 100
            ? batches
                  .sublist(batches.length - 100)
                  .map((e) => e.toJson())
                  .toList()
            : batches.map((e) => e.toJson()).toList(),
      };
      final tmp = File('$_jobsFilePath.tmp');
      await tmp.writeAsString(jsonEncode(snapshot), flush: true);
      final target = File(_jobsFilePath);
      try {
        await tmp.rename(target.path);
      } catch (_) {
        if (await target.exists()) {
          await target.delete();
        }
        await tmp.rename(target.path);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('mux persist error: $e');
    }
  }

  // ---------------------------------------------------------------------------
  // 与 DownloadService 的衔接：自动入队 / 删除前取消 / 恢复 muxPending
  // ---------------------------------------------------------------------------

  void attach(DownloadService downloadService) {
    _downloadService = downloadService;
    downloadService.localMuxAutoEnqueue = _onDownloadCompleted;
    downloadService.beforeDeleteEntryDir = (entryDir) =>
        cancelForEntryDir(entryDir);
    downloadService.beforeDeletePageDir = (pageDir) =>
        cancelForEntryDir(pageDir, subtree: true);
    unawaited(
      start()
          .then((_) => downloadService.waitForInitialization)
          .then((_) => recoverPendingEntries(downloadService.downloadList))
          .catchError((Object e) {
            if (kDebugMode) debugPrint('mux attach recover error: $e');
          }),
    );
  }

  /// _completeDownload 写 isCompleted 后同步调用；返回 true 表示已设置 muxPending
  /// 并入队（实际处理异步，不阻塞 nextDownload）。
  bool _onDownloadCompleted(BiliDownloadEntryInfo entry) {
    if (!_started || engine == null) return false;
    final info = inspectMuxEntrySync(entry);
    if (!info.eligibility.canMerge) return false;
    final existing = _latestJobByKey(info.entryKey);
    if (existing != null) {
      if (!existing.status.isTerminal) {
        entry.muxPending = true;
        return true;
      }
      return false;
    }
    _createAutoJob(entry, info);
    return true;
  }

  void _createAutoJob(BiliDownloadEntryInfo entry, MuxSourceInfo info) {
    final item = buildMuxPreflightItem(entry, info);
    if (item.kind != MuxJobKind.merge) return;
    final now = _now();
    final batchId = _newId();
    final job = MuxJob(
      id: _newId(),
      batchId: batchId,
      entryKey: item.entryKey,
      entryDir: entry.entryDirPath,
      typeTag: entry.typeTag,
      title: _jobTitle(entry),
      baseName: item.baseName,
      kind: MuxJobKind.merge,
      videoPath: item.videoPath,
      audioPath: item.audioPath,
      videoSize: item.videoSize,
      videoMtimeMs: item.videoMtimeMs,
      audioSize: item.audioSize,
      audioMtimeMs: item.audioMtimeMs,
      containerStrategy: MuxContainerStrategy.auto,
      conflictPolicy: MuxConflictPolicy.rename,
      sourceFingerprint: info.entryKey,
      auto: true,
      status: MuxJobStatus.queued,
      createdAt: now,
      updatedAt: now,
    );
    jobs.add(job);
    batches.add(
      MuxBatchRecord(
        id: batchId,
        createdAt: now,
        jobIds: [job.id],
        skipped: const [],
      ),
    );
    _usedBatchIds.add(batchId);
    entry.muxPending = true;
    _notify();
    unawaited(_persist());
    unawaited(_pump());
  }

  /// 恢复 entry.muxPending=true 但 jobs.json 中没有对应任务/任务的条目。
  Future<void> recoverPendingEntries(
    List<BiliDownloadEntryInfo> entries,
  ) async {
    await start();
    for (final entry in entries) {
      if (!entry.muxPending || !entry.isCompleted) continue;
      final info = inspectMuxEntrySync(entry);
      final existing = jobs.where((j) => j.entryKey == info.entryKey).toList();
      if (existing.isNotEmpty) {
        final active = existing.firstWhereOrNull((j) => !j.status.isTerminal);
        if (active != null) continue;
        // 已有终态任务（成功/失败/取消）不再自动重入队，清掉悬挂标记。
        await _setEntryPending(entry, false);
        continue;
      }
      if (!info.eligibility.canMerge || engine == null) {
        await _setEntryPending(entry, false);
        continue;
      }
      _createAutoJob(entry, info);
    }
  }

  Future<void> _setEntryPending(
    BiliDownloadEntryInfo entry,
    bool pending,
  ) async {
    entry.muxPending = pending;
    final ds = _downloadService;
    if (ds != null) {
      try {
        await ds.updateEntryMuxPending(entry, pending);
      } catch (_) {}
    }
  }

  Future<void> _clearEntryPending(MuxJob job) async {
    final ds = _downloadService;
    if (ds == null) return;
    for (final entry in ds.downloadList) {
      if (entry.entryDirPath == job.entryDir && entry.typeTag == job.typeTag) {
        if (entry.muxPending) {
          await _setEntryPending(entry, false);
        }
        return;
      }
    }
  }

  /// 删除缓存目录之前调用：取消该目录（或子树）下所有未完成任务并等待释放。
  Future<void> cancelForEntryDir(String dirPath, {bool subtree = false}) async {
    await start();
    final norm = p.normalize(dirPath);
    final targets = jobs.where((job) {
      if (job.status.isTerminal) return false;
      final d = p.normalize(job.entryDir);
      if (p.equals(norm, d)) return true;
      return subtree && p.isWithin(norm, d);
    }).toList();
    for (final job in targets) {
      await cancelJob(job.id);
    }
  }

  // ---------------------------------------------------------------------------
  // 预检
  // ---------------------------------------------------------------------------

  String _jobTitle(BiliDownloadEntryInfo entry) {
    final show = entry.showTitle.trim();
    if (show.isNotEmpty) return show;
    return entry.title.trim();
  }

  Future<MuxPreflightPlan> buildPreflight(
    List<BiliDownloadEntryInfo> entries,
  ) async {
    final items = <MuxPreflightItem>[];
    for (final entry in entries) {
      final info = await inspectMuxEntry(entry);
      items.add(buildMuxPreflightItem(entry, info));
    }
    return MuxPreflightPlan(items: items);
  }

  Future<MuxSaveLocation> defaultLocation() async =>
      _defaultLocation ??= await saver.defaultLocation();

  Future<MuxSaveLocation> preferredLocation() async =>
      _lastLocation ?? await defaultLocation();

  Future<MuxPickResult> pickLocation({String? initialDirectory}) async {
    final result = await saver.pickLocation(initialDirectory: initialDirectory);
    if (!result.canceled && result.location != null) {
      _lastLocation = result.location;
    }
    return result;
  }

  Future<MuxPermissionState> permissionState(MuxSaveLocation location) =>
      saver.permissionState(location);

  Future<MuxPermissionState> requestPermission(MuxSaveLocation location) =>
      saver.requestPermission(location);

  Future<bool> openSettings() => saver.openSettings();

  /// 预检综合评估：目标可写性、暂存/目标卷空间、权限。
  Future<MuxPreflightAssessment> assessForPlan(
    MuxPreflightPlan plan,
    MuxSaveLocation location,
  ) async {
    final targetProbe = await saver.probeLocation(location);
    final stagingFreeRaw = await diskProbe.freeBytes(baseDir);
    int? stagingFree = stagingFreeRaw >= 0 ? stagingFreeRaw : null;
    int? targetFree = targetProbe.freeBytes;
    var same = location.path != null
        ? muxPathsLikelySameVolume(baseDir, location.path!)
        : true;
    if (targetFree == null) {
      // 目标卷可用空间未知（如部分 SAF 提供商）：保守按同卷估算。
      targetFree = stagingFree;
      same = true;
    }
    final space = assessMuxSpace(
      outputBytes: plan.estimatedOutputBytes,
      stagingFreeBytes: stagingFree,
      targetFreeBytes: targetFree,
      sameVolume: same,
    );
    MuxPermissionState permission;
    try {
      permission = await saver.permissionState(location);
    } catch (_) {
      permission = MuxPermissionState.unavailable;
    }
    String? errorCode;
    String? errorMessage;
    if (!targetProbe.available) {
      errorCode = targetProbe.code ?? 'targetNotWritable';
      errorMessage = targetProbe.message ?? muxErrorText(errorCode, null);
    } else if (!space.ok) {
      errorCode = 'insufficientSpace';
      errorMessage = space.message ?? muxErrorText(errorCode, null);
    }
    return MuxPreflightAssessment(
      space: space,
      target: targetProbe,
      permission: permission,
      errorCode: errorCode,
      errorMessage: errorMessage,
    );
  }

  // ---------------------------------------------------------------------------
  // 入队
  // ---------------------------------------------------------------------------

  Future<MuxEnqueueResult> enqueueBatch({
    required MuxPreflightPlan plan,
    MuxContainerStrategy containerStrategy = MuxContainerStrategy.auto,
    MuxConflictPolicy conflictPolicy = MuxConflictPolicy.rename,
    MuxSaveLocation? location,
    String? batchId,
  }) async {
    await start();
    if (engine == null) {
      return const MuxEnqueueResult(
        ok: false,
        errorCode: 'engineUnavailable',
        errorMessage: '合并内核尚未就绪，无法创建任务',
      );
    }
    final eligible = plan.eligibleItems.toList();
    if (eligible.isEmpty) {
      return const MuxEnqueueResult(
        ok: false,
        errorCode: 'nothingToSave',
        errorMessage: '没有可合并或可导出的项目',
      );
    }
    if (batchId != null && _usedBatchIds.contains(batchId)) {
      return const MuxEnqueueResult(
        ok: false,
        errorCode: 'duplicateBatch',
        errorMessage: '该批次已提交，请勿重复提交',
      );
    }
    final resolvedLocation = location ?? await preferredLocation();
    final assessment = await assessForPlan(plan, resolvedLocation);
    if (!assessment.ok) {
      return MuxEnqueueResult(
        ok: false,
        errorCode: assessment.errorCode ?? 'insufficientSpace',
        errorMessage: assessment.errorMessage ?? assessment.space.message,
        space: assessment.space,
      );
    }

    // 清理同指纹的 needsPermission 旧任务（用户重新确认时允许换位置/策略）。
    final toReplace = eligible
        .map((item) => item.entryKey)
        .toSet()
        .expand(
          (key) => jobs.where(
            (j) =>
                j.entryKey == key && j.status == MuxJobStatus.needsPermission,
          ),
        )
        .toList();
    for (final old in toReplace) {
      await cancelJob(old.id);
    }

    final newBatchId = batchId ?? _newId();
    final now = _now();
    final created = <MuxJob>[];
    final deduped = <MuxJob>[];
    for (final item in eligible) {
      final existing = jobs.firstWhereOrNull(
        (j) => j.entryKey == item.entryKey && j.status.isActive,
      );
      if (existing != null) {
        deduped.add(existing);
        continue;
      }
      final job = MuxJob(
        id: _newId(),
        batchId: newBatchId,
        entryKey: item.entryKey,
        entryDir: item.entry.entryDirPath,
        typeTag: item.entry.typeTag,
        title: _jobTitle(item.entry),
        baseName: item.baseName,
        kind: item.kind!,
        videoPath: item.videoPath,
        audioPath: item.audioPath,
        videoSize: item.videoSize,
        videoMtimeMs: item.videoMtimeMs,
        audioSize: item.audioSize,
        audioMtimeMs: item.audioMtimeMs,
        containerStrategy: containerStrategy,
        conflictPolicy: conflictPolicy,
        sourceFingerprint: item.entryKey,
        auto: false,
        targetDescription: resolvedLocation.description,
        locationJson: resolvedLocation.toJson(),
        status: MuxJobStatus.queued,
        createdAt: now,
        updatedAt: now,
      );
      created.add(job);
    }
    if (created.isEmpty) {
      // 全部因运行中任务去重：仍视为成功，不创建新任务。
      return MuxEnqueueResult(
        ok: true,
        batchId: newBatchId,
        enqueued: const [],
        deduped: deduped,
        skipped: plan.skippedItems.toList(),
      );
    }
    final batch = MuxBatchRecord(
      id: newBatchId,
      createdAt: now,
      jobIds: created.map((e) => e.id).toList(),
      skipped: plan.skippedItems
          .map(
            (item) => MuxSkippedEntry(
              title: item.title,
              reason:
                  (item.reason ?? MuxIneligibleReason.unsupportedType).message,
            ),
          )
          .toList(),
    );
    jobs.addAll(created);
    batches.add(batch);
    if (batches.length > 100) {
      batches.removeRange(0, batches.length - 100);
    }
    _usedBatchIds.add(newBatchId);
    _lastLocation = resolvedLocation;
    _notify();
    await _persist();
    unawaited(_pump());
    return MuxEnqueueResult(
      ok: true,
      batchId: newBatchId,
      enqueued: created,
      deduped: deduped,
      skipped: plan.skippedItems.toList(),
      space: assessment.space,
    );
  }

  // ---------------------------------------------------------------------------
  // 单并发工作循环
  // ---------------------------------------------------------------------------

  Future<void> _pump() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (true) {
        MuxJob? next;
        for (final job in jobs) {
          if (job.cancelRequested) continue;
          if (job.status == MuxJobStatus.queued ||
              job.status == MuxJobStatus.validating ||
              job.status == MuxJobStatus.ready) {
            next = job;
            break;
          }
        }
        if (next == null) break;
        await _processJob(next);
      }
    } finally {
      _pumping = false;
    }
  }

  Future<void> _processJob(MuxJob job) async {
    if (job.cancelRequested) {
      await _finishCanceled(job);
      return;
    }
    final settled = Completer<void>();
    _settled[job.id] = settled;
    try {
      if (job.status == MuxJobStatus.ready) {
        await _publish(job);
        return;
      }
      job.status = MuxJobStatus.validating;
      job.updatedAt = _now();
      _notify();
      final validation = await _validateSource(job);
      if (validation.code != null) {
        await _fail(job, validation.code!, validation.message ?? '');
        return;
      }
      if (job.cancelRequested) {
        await _finishCanceled(job);
        return;
      }
      final engine = this.engine;
      if (engine == null) {
        await _fail(job, 'noEngine', '合并内核尚未就绪');
        return;
      }
      if (job.locationJson == null) {
        final loc = await defaultLocation();
        job.locationJson = loc.toJson();
        job.targetDescription = loc.description;
      }
      if (job.auto) {
        final spaceCheck = await _assessAutoSpace(job);
        if (spaceCheck != null) {
          await _fail(job, 'insufficientSpace', spaceCheck);
          return;
        }
      }
      job.status = MuxJobStatus.queued;
      job.updatedAt = _now();
      _notify();
      await _persist();
      if (job.cancelRequested) {
        await _finishCanceled(job);
        return;
      }
      await _muxAndPublish(job);
    } catch (e) {
      await _fail(job, 'muxFailed', '合并任务异常：$e');
    } finally {
      _settled.remove(job.id);
      if (!settled.isCompleted) settled.complete();
    }
  }

  Future<String?> _assessAutoSpace(MuxJob job) async {
    try {
      final loc = MuxSaveLocation.fromJson(job.locationJson!);
      final output = job.kind == MuxJobKind.merge
          ? job.videoSize + job.audioSize
          : job.videoSize;
      final stagingFreeRaw = await diskProbe.freeBytes(baseDir);
      final targetProbe = await saver.probeLocation(loc);
      int? stagingFree = stagingFreeRaw >= 0 ? stagingFreeRaw : null;
      int? targetFree = targetProbe.freeBytes;
      var same = loc.path != null
          ? muxPathsLikelySameVolume(baseDir, loc.path!)
          : true;
      if (targetFree == null) {
        targetFree = stagingFree;
        same = true;
      }
      final report = assessMuxSpace(
        outputBytes: output,
        stagingFreeBytes: stagingFree,
        targetFreeBytes: targetFree,
        sameVolume: same,
      );
      return report.ok ? null : (report.message ?? '存储空间不足');
    } catch (_) {
      return null;
    }
  }

  Future<({String? code, String? message})> _validateSource(MuxJob job) async {
    final vPath = job.videoPath;
    if (vPath == null || vPath.isEmpty) {
      return (code: 'sourceMissing', message: '缺少源分片路径，请重新缓存');
    }
    final vFile = File(vPath);
    FileStat? vStat;
    try {
      vStat = await vFile.stat();
    } catch (_) {}
    if (vStat == null || vStat.type == FileSystemEntityType.notFound) {
      return (code: 'sourceMissing', message: '缺少视频分片，请重新缓存（不会联网重拉）');
    }
    if (vStat.size <= 0) {
      return (code: 'sourceEmpty', message: '视频分片为空，请重新缓存（不会联网重拉）');
    }
    int aSize = 0;
    int aMtime = 0;
    if (job.kind == MuxJobKind.merge) {
      final aPath = job.audioPath;
      if (aPath == null || aPath.isEmpty) {
        return (code: 'sourceMissing', message: '缺少音频分片，请重新缓存（不会联网重拉）');
      }
      FileStat? aStat;
      try {
        aStat = await File(aPath).stat();
      } catch (_) {}
      if (aStat == null || aStat.type == FileSystemEntityType.notFound) {
        return (code: 'sourceMissing', message: '缺少音频分片，请重新缓存（不会联网重拉）');
      }
      if (aStat.size <= 0) {
        return (code: 'sourceEmpty', message: '音频分片为空，请重新缓存（不会联网重拉）');
      }
      aSize = aStat.size;
      aMtime = aStat.modified.millisecondsSinceEpoch;
    } else {
      aSize = job.audioSize;
      aMtime = job.audioMtimeMs;
    }
    final current = computeMuxFingerprint(
      entryDir: job.entryDir,
      typeTag: job.typeTag,
      videoSize: vStat.size,
      videoMtimeMs: vStat.modified.millisecondsSinceEpoch,
      audioSize: aSize,
      audioMtimeMs: aMtime,
    );
    if (current != job.sourceFingerprint) {
      return (code: 'sourceChanged', message: '源分片已被修改（大小或修改时间变化），请重新发起合并');
    }
    return (code: null, message: null);
  }

  Future<List<String>> _planContainers(MuxJob job) async {
    final engine = this.engine;
    if (engine == null) return const [];
    MuxProbeResult? videoProbe;
    MuxProbeResult? audioProbe;
    try {
      if (job.videoPath != null) {
        videoProbe = await engine.probe(job.videoPath!);
      }
    } catch (_) {}
    try {
      if (job.kind == MuxJobKind.merge && job.audioPath != null) {
        audioProbe = await engine.probe(job.audioPath!);
      }
    } catch (_) {}
    return planMuxContainers(
      strategy: job.containerStrategy,
      kind: job.kind,
      videoProbe: videoProbe,
      audioProbe: audioProbe,
    );
  }

  Future<void> _muxAndPublish(MuxJob job) async {
    final engine = this.engine!;
    final containers = await _planContainers(job);
    if (containers.isEmpty) {
      await _fail(job, 'probeFailed', '无法确定输出容器');
      return;
    }
    var lastCode = 'muxFailed';
    var lastMessage = '合并失败';
    job.failedContainers.clear();
    job.fallbackUsed = false;
    for (var i = 0; i < containers.length; i++) {
      final container = containers[i];
      if (job.cancelRequested) {
        await _finishCanceled(job);
        return;
      }
      if (i > 0) {
        job.fallbackUsed = true;
      }
      final stagingDir = _stagingDir(job);
      try {
        final dir = Directory(stagingDir);
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
        await dir.create(recursive: true);
      } catch (e) {
        await _fail(job, 'targetNotWritable', '无法创建暂存目录：$e');
        return;
      }
      job.container = container;
      job.stagingPath = p.join(stagingDir, 'output.$container');
      job.status = MuxJobStatus.muxing;
      job.attempts += 1;
      job.progress = 0;
      job.publishProgress = 0;
      job.errorCode = null;
      job.errorMessage = null;
      job.startedAt ??= _now();
      job.updatedAt = _now();
      job.triedContainers.add(container);
      _notify();
      await _persist();

      final partPath = '${job.stagingPath}.part';
      try {
        await engine.mux(
          inputPaths: job.inputPaths,
          outputPath: partPath,
          container: container,
          onProgress: (written, total) {
            if (job.status != MuxJobStatus.muxing) return;
            job.progress = total > 0 ? (written / total).clamp(0.0, 1.0) : 0.0;
            job.updatedAt = _now();
            _notify();
          },
          isCancelled: () => job.cancelRequested,
        );
      } catch (e) {
        await _deleteOwnStaging(job);
        if (job.cancelRequested ||
            (e is MuxException &&
                (e.code == 'cancelled' || e.code == 'canceled'))) {
          await _finishCanceled(job);
          return;
        }
        if (e is MuxException) {
          lastCode = e.code.isEmpty ? 'muxFailed' : e.code;
          lastMessage = e.message;
        } else {
          lastCode = 'muxFailed';
          lastMessage = '$e';
        }
        job.failedContainers.add(container);
        continue;
      }
      if (job.cancelRequested) {
        await _finishCanceled(job);
        return;
      }
      final partFile = File(partPath);
      var partLen = 0;
      try {
        partLen = await partFile.length();
      } catch (_) {}
      if (partLen <= 0) {
        await _deleteOwnStaging(job);
        await _fail(job, 'verifyFailed', '合并未生成有效成品');
        return;
      }
      job.status = MuxJobStatus.verifying;
      job.updatedAt = _now();
      _notify();
      try {
        await partFile.rename(job.stagingPath);
      } catch (e) {
        await _deleteOwnStaging(job);
        await _fail(job, 'verifyFailed', '整理暂存成品失败：$e');
        return;
      }
      try {
        final result = await engine.probe(job.stagingPath);
        final ok = job.kind == MuxJobKind.merge
            ? (result.hasVideo && result.hasAudio)
            : result.hasAudio;
        if (!ok) {
          await _deleteOwnStaging(job);
          await _fail(
            job,
            'verifyFailed',
            job.kind == MuxJobKind.merge
                ? '合并结果校验失败：缺少视频或音频轨'
                : '导出结果校验失败：缺少音频轨',
          );
          return;
        }
      } catch (e) {
        await _deleteOwnStaging(job);
        await _fail(job, 'verifyFailed', '成品校验失败：$e');
        return;
      }
      job.progress = 1.0;
      job.status = MuxJobStatus.ready;
      job.updatedAt = _now();
      _notify();
      await _persist();
      await _publish(job);
      return;
    }
    await _fail(job, lastCode, lastMessage);
  }

  Future<void> _publish(MuxJob job) async {
    if (job.cancelRequested) {
      await _finishCanceled(job);
      return;
    }
    final staging = File(job.stagingPath);
    if (job.stagingPath.isEmpty ||
        !await staging.exists() ||
        await staging.length() <= 0) {
      await _fail(job, 'verifyFailed', '暂存成品不存在或为空，请重试重新合并');
      return;
    }
    // 发布前再次校验源指纹：m4s 被外部修改时拒绝使用旧 staging。
    final vStat = await _safeStat(job.videoPath);
    final aStat = job.kind == MuxJobKind.merge
        ? await _safeStat(job.audioPath)
        : null;
    if (vStat == null || (job.kind == MuxJobKind.merge && aStat == null)) {
      await _fail(job, 'sourceMissing', '源分片缺失，无法保存');
      return;
    }
    final current = computeMuxFingerprint(
      entryDir: job.entryDir,
      typeTag: job.typeTag,
      videoSize: vStat.size,
      videoMtimeMs: vStat.modified.millisecondsSinceEpoch,
      audioSize: aStat?.size ?? job.audioSize,
      audioMtimeMs: aStat?.modified.millisecondsSinceEpoch ?? job.audioMtimeMs,
    );
    if (current != job.sourceFingerprint) {
      await _fail(job, 'sourceChanged', '源分片已被外部修改，已拒绝使用旧暂存文件，请重新合并');
      return;
    }
    MuxSaveLocation location;
    if (job.locationJson != null) {
      location = MuxSaveLocation.fromJson(job.locationJson!);
    } else {
      location = await defaultLocation();
      job.locationJson = location.toJson();
      job.targetDescription = location.description;
    }
    final canPublish = await _ensurePermission(job, location);
    if (!canPublish) return;
    if (job.cancelRequested) {
      await _finishCanceled(job);
      return;
    }
    job.status = MuxJobStatus.publishing;
    job.publishProgress = 0;
    job.errorCode = null;
    job.errorMessage = null;
    job.updatedAt = _now();
    _notify();
    await _persist();

    final outcome = await saver.publish(
      MuxPublishRequest(
        jobId: job.id,
        stagingPath: job.stagingPath,
        baseName: job.baseName,
        container: job.container!,
        conflictPolicy: job.conflictPolicy,
        location: location,
        onProgress: (written, total) {
          if (job.status != MuxJobStatus.publishing) return;
          job.publishProgress = total > 0
              ? (written / total).clamp(0.0, 1.0)
              : 0.0;
          _notify();
        },
        isCancelled: () => job.cancelRequested,
      ),
    );
    switch (outcome.status) {
      case MuxPublishStatus.saved:
        job.status = MuxJobStatus.done;
        job.skipped = false;
        job.savedName = outcome.savedName;
        job.savedPath = outcome.savedPath;
        job.targetDescription = location.description;
        job.progress = 1.0;
        job.publishProgress = 1.0;
        job.errorCode = null;
        job.errorMessage = null;
        job.finishedAt = _now();
        job.updatedAt = _now();
        await _deleteOwnStaging(job);
        _notify();
        await _persist();
        await _clearEntryPending(job);
        _notify();
      case MuxPublishStatus.skipped:
        job.status = MuxJobStatus.done;
        job.skipped = true;
        job.savedName = outcome.savedName;
        job.savedPath = null;
        job.targetDescription = location.description;
        job.errorCode = null;
        job.errorMessage = '同名文件已存在，已跳过';
        job.finishedAt = _now();
        job.updatedAt = _now();
        await _deleteOwnStaging(job);
        _notify();
        await _persist();
        await _clearEntryPending(job);
        _notify();
      case MuxPublishStatus.needsPermission:
        await _markNeedsPermission(
          job,
          outcome.errorCode ?? 'permissionDenied',
          outcome.errorMessage,
        );
      case MuxPublishStatus.failed:
        await _fail(
          job,
          outcome.errorCode ?? 'publishFailed',
          outcome.errorMessage ?? '保存到目标位置失败',
        );
      case MuxPublishStatus.canceled:
        await _finishCanceled(job);
    }
  }

  Future<bool> _ensurePermission(MuxJob job, MuxSaveLocation location) async {
    MuxPermissionState state;
    try {
      state = await saver.permissionState(location);
    } catch (e) {
      await _fail(job, 'publishFailed', '检查保存权限失败：$e');
      return false;
    }
    if (state == MuxPermissionState.granted) return true;
    if (state == MuxPermissionState.unavailable) {
      await _fail(job, 'targetNotWritable', '保存目录不可写，请检查权限或选择其他位置');
      return false;
    }
    if (state == MuxPermissionState.denied) {
      MuxPermissionState requested;
      try {
        requested = await saver.requestPermission(location);
      } catch (_) {
        requested = MuxPermissionState.denied;
      }
      if (requested == MuxPermissionState.granted) return true;
      state = requested;
    }
    final String code;
    String? message;
    switch (state) {
      case MuxPermissionState.permanentlyDenied:
        code = 'permissionPermanentlyDenied';
      case MuxPermissionState.denied:
        code = location.kind == 'tree'
            ? 'safPermissionRevoked'
            : 'permissionDenied';
      case MuxPermissionState.revoked:
        code = location.kind == 'tree'
            ? 'safPermissionRevoked'
            : (location.kind == 'picked' || location.kind == 'bookmark'
                  ? 'pickedAuthInvalid'
                  : 'permissionRevoked');
      case MuxPermissionState.unavailable:
        code = 'targetNotWritable';
      case MuxPermissionState.granted:
        return true;
    }
    await _markNeedsPermission(job, code, message);
    return false;
  }

  Future<void> _markNeedsPermission(
    MuxJob job,
    String code,
    String? message,
  ) async {
    job.status = MuxJobStatus.needsPermission;
    job.errorCode = code;
    job.errorMessage = muxErrorText(code, message);
    job.updatedAt = _now();
    _notify();
    await _persist();
  }

  Future<FileStat?> _safeStat(String? path) async {
    if (path == null) return null;
    try {
      final stat = await File(path).stat();
      if (stat.type == FileSystemEntityType.notFound) return null;
      return stat;
    } catch (_) {
      return null;
    }
  }

  Future<void> _fail(MuxJob job, String code, String message) async {
    if (job.status == MuxJobStatus.canceled) return;
    job.status = MuxJobStatus.failed;
    job.errorCode = code;
    job.errorMessage = muxErrorText(code, message);
    job.finishedAt = _now();
    job.updatedAt = _now();
    await _deleteOwnStaging(job);
    _notify();
    await _persist();
    await _clearEntryPending(job);
    _notify();
  }

  Future<void> _finishCanceled(MuxJob job) async {
    if (job.status == MuxJobStatus.canceled) return;
    job.status = MuxJobStatus.canceled;
    job.errorCode = 'canceled';
    job.errorMessage = '已取消';
    job.finishedAt = _now();
    job.updatedAt = _now();
    await _deleteOwnStaging(job);
    _notify();
    await _persist();
    await _clearEntryPending(job);
    _notify();
  }

  // ---------------------------------------------------------------------------
  // 取消与重试
  // ---------------------------------------------------------------------------

  Future<void> cancelJob(String jobId) async {
    await start();
    final job = jobById(jobId);
    if (job == null || job.status.isTerminal) return;
    job.cancelRequested = true;
    final settled = _settled[jobId];
    if (settled != null) {
      // 正在 worker 中：等待内核/发布循环检查 isCancelled 后释放暂存与文件句柄。
      await settled.future;
      return;
    }
    await _finishCanceled(job);
  }

  Future<void> retryJob(String jobId) async {
    await start();
    final job = jobById(jobId);
    if (job == null) return;
    if (job.status == MuxJobStatus.needsPermission) {
      if (await _stagingUsable(job)) {
        job.status = MuxJobStatus.ready;
      } else {
        await _deleteOwnStaging(job);
        job.status = MuxJobStatus.queued;
        job.progress = 0;
      }
      job.errorCode = null;
      job.errorMessage = null;
      job.cancelRequested = false;
      job.updatedAt = _now();
      _notify();
      await _persist();
      unawaited(_pump());
      return;
    }
    if (job.status == MuxJobStatus.failed ||
        job.status == MuxJobStatus.canceled) {
      job.status = MuxJobStatus.queued;
      job.cancelRequested = false;
      job.errorCode = null;
      job.errorMessage = null;
      job.skipped = false;
      job.savedName = null;
      job.savedPath = null;
      job.finishedAt = null;
      job.progress = 0;
      job.publishProgress = 0;
      job.failedContainers.clear();
      job.fallbackUsed = false;
      job.updatedAt = _now();
      _notify();
      await _persist();
      unawaited(_pump());
    }
  }

  /// 需要权限/授权失效的任务：重新选择保存位置后重试（选择器取消不算失败，任务保留）。
  Future<MuxPickResult> changeJobLocationAndRetry(String jobId) async {
    await start();
    final job = jobById(jobId);
    if (job == null) return const MuxPickResult.cancel();
    MuxSaveLocation? old;
    if (job.locationJson != null) {
      old = MuxSaveLocation.fromJson(job.locationJson!);
    }
    final picked = await pickLocation(initialDirectory: old?.path);
    if (picked.canceled || picked.location == null) return picked;
    job
      ..locationJson = picked.location!.toJson()
      ..targetDescription = picked.location!.description
      ..errorCode = null
      ..errorMessage = null
      ..updatedAt = _now();
    _notify();
    await _persist();
    await retryJob(jobId);
    return picked;
  }

  // ---------------------------------------------------------------------------
  // 暂存清理（只删自有 staging 与 .part）
  // ---------------------------------------------------------------------------

  String _stagingDir(MuxJob job) => p.join(_stagingRoot, job.id);

  Future<bool> _stagingUsable(MuxJob job) async {
    if (job.stagingPath.isEmpty) return false;
    final file = File(job.stagingPath);
    try {
      if (!await file.exists() || await file.length() <= 0) return false;
    } catch (_) {
      return false;
    }
    final vStat = await _safeStat(job.videoPath);
    final aStat = job.kind == MuxJobKind.merge
        ? await _safeStat(job.audioPath)
        : null;
    if (vStat == null || (job.kind == MuxJobKind.merge && aStat == null)) {
      return false;
    }
    final current = computeMuxFingerprint(
      entryDir: job.entryDir,
      typeTag: job.typeTag,
      videoSize: vStat.size,
      videoMtimeMs: vStat.modified.millisecondsSinceEpoch,
      audioSize: aStat?.size ?? job.audioSize,
      audioMtimeMs: aStat?.modified.millisecondsSinceEpoch ?? job.audioMtimeMs,
    );
    return current == job.sourceFingerprint;
  }

  /// 只删除该任务自己的 staging 目录（含 .part），不碰任何缓存分片与成品。
  Future<void> _deleteOwnStaging(MuxJob job) async {
    final dirPath = _stagingDir(job);
    if (dirPath.isEmpty || !p.isWithin(_stagingRoot, dirPath)) return;
    try {
      final dir = Directory(dirPath);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
    if (job.stagingPath.isNotEmpty) {
      try {
        final part = File('${job.stagingPath}.part');
        if (await part.exists()) await part.delete();
      } catch (_) {}
    }
  }

  // ---------------------------------------------------------------------------
  // 查询 / 监听
  // ---------------------------------------------------------------------------

  MuxJob? jobById(String id) {
    for (final job in jobs) {
      if (job.id == id) return job;
    }
    return null;
  }

  MuxBatchRecord? batchById(String? id) {
    if (id == null) return null;
    for (final batch in batches) {
      if (batch.id == id) return batch;
    }
    return null;
  }

  MuxJob? _latestJobByKey(String entryKey) {
    for (var i = jobs.length - 1; i >= 0; i--) {
      if (jobs[i].entryKey == entryKey) return jobs[i];
    }
    return null;
  }

  /// 当前缓存条目对应的最新任务（按当前源指纹精确匹配；外部修改后不再命中旧任务）。
  MuxJob? latestJobForEntry(BiliDownloadEntryInfo entry) {
    final info = inspectMuxEntrySync(entry);
    return _latestJobByKey(info.entryKey);
  }

  List<MuxJob> jobsForEntryDir(String entryDir) => jobs
      .where((e) => p.equals(p.normalize(e.entryDir), p.normalize(entryDir)))
      .toList();

  List<MuxJob> activeJobs() => jobs.where((e) => e.status.isActive).toList();

  List<MuxBatchRecord> recentBatches({int limit = 20}) {
    if (batches.length <= limit) return List.of(batches.reversed);
    return batches.sublist(batches.length - limit).reversed.toList();
  }

  void _notify() {
    revision.value++;
    jobs.refresh();
  }

  int _now() => DateTime.now().millisecondsSinceEpoch;

  String _newId() => _uuid.v4();

  /// 等待队列空闲（测试辅助；needsPermission/failed 等非活动状态不阻塞）。
  Future<void> waitUntilIdle({
    Duration timeout = const Duration(seconds: 15),
  }) async {
    await start();
    final stopwatch = Stopwatch()..start();
    while (true) {
      final busy = _pumping || jobs.any((j) => j.status.isActive);
      if (!busy) return;
      if (stopwatch.elapsed > timeout) {
        throw TimeoutException('等待 mux 任务空闲超时');
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }
}

/// 汇总统计（任务面板/底部任务条）。
MuxTaskSummary summarizeMuxJobs(
  Iterable<MuxJob> jobs, {
  Iterable<MuxSkippedEntry> selectedSkipped = const [],
}) {
  var success = 0;
  var skipped = selectedSkipped.length;
  var failed = 0;
  var running = 0;
  var waiting = 0;
  var needsPermission = 0;
  var fallbacks = 0;
  for (final job in jobs) {
    if (job.fallbackUsed && job.status != MuxJobStatus.canceled) {
      fallbacks++;
    }
    switch (job.status) {
      case MuxJobStatus.done:
        if (job.skipped) {
          skipped++;
        } else {
          success++;
        }
      case MuxJobStatus.failed:
        failed++;
      case MuxJobStatus.needsPermission:
        needsPermission++;
      case MuxJobStatus.muxing:
      case MuxJobStatus.verifying:
      case MuxJobStatus.publishing:
        running++;
      case MuxJobStatus.validating:
      case MuxJobStatus.queued:
      case MuxJobStatus.ready:
        waiting++;
      case MuxJobStatus.canceled:
        break;
    }
  }
  return MuxTaskSummary(
    total: jobs.length + selectedSkipped.length,
    success: success,
    skipped: skipped,
    failed: failed,
    running: running,
    waiting: waiting,
    needsPermission: needsPermission,
    fallbacks: fallbacks,
  );
}
