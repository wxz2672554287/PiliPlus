import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/download_service.dart';
import 'package:PiliPlus/services/mux/android_mux_saver.dart';
import 'package:PiliPlus/services/mux/mux_disk.dart';
import 'package:PiliPlus/services/mux/mux_engine.dart';
import 'package:PiliPlus/services/mux/mux_entry_inspector.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive.dart';
import 'package:path/path.dart' as p;

import 'mux_test_support.dart';

class RecordingDownloadService extends DownloadService {
  int deleteDownloadCalls = 0;
  int deletePageCalls = 0;
  int pendingWrites = 0;

  @override
  void initDownloadList() {
    waitForInitialization = Future<void>.value();
  }

  @override
  Future<void> deleteDownload({
    required BiliDownloadEntryInfo entry,
    bool removeList = false,
    bool removeQueue = false,
    bool refresh = true,
    bool downloadNext = true,
  }) async {
    deleteDownloadCalls++;
  }

  @override
  Future<void> deletePage({
    required String pageDirPath,
    bool refresh = true,
  }) async {
    deletePageCalls++;
  }

  @override
  Future<void> updateEntryMuxPending(
    BiliDownloadEntryInfo entry,
    bool pending,
  ) async {
    pendingWrites++;
    entry.muxPending = pending;
  }
}

class _FakeAndroidBridge implements AndroidMuxBridge {
  int sdk = 28;
  MuxPermissionState legacy = MuxPermissionState.denied;
  MuxPermissionState requestResult = MuxPermissionState.denied;
  int legacyChecks = 0;
  int requestCalls = 0;
  bool settingsOpened = false;
  Map<String, dynamic> tree = {'present': false, 'valid': false};
  Map<String, dynamic> downloadsResult = {
    'status': 'saved',
    'savedName': 'out.mp4',
    'savedPath': 'content://downloads/1',
  };

  @override
  Future<int> sdkInt() async => sdk;

  @override
  Future<MuxPermissionState> checkLegacyStoragePermission() async {
    legacyChecks++;
    return legacy;
  }

  @override
  Future<MuxPermissionState> requestLegacyStoragePermission() async {
    requestCalls++;
    legacy = requestResult;
    return requestResult;
  }

  @override
  Future<bool> openAppSettings() async {
    settingsOpened = true;
    return true;
  }

  @override
  Future<Map<String, dynamic>?> pickTree() async => null;

  @override
  Future<Map<String, dynamic>> currentTree() async => tree;

  @override
  Future<void> clearTree() async {}

  @override
  Future<Map<String, dynamic>> publishToDownloads({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  }) async => downloadsResult;

  @override
  Future<Map<String, dynamic>> publishToTree({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  }) async => downloadsResult;

  @override
  Future<void> cancelPublish(String jobId) async {}

  @override
  Future<int> freeSpace(String path) async => kTestHugeDisk;
}

Future<void> _waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final sw = Stopwatch()..start();
  while (!condition()) {
    if (sw.elapsed > timeout) {
      throw TimeoutException('waitFor timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late Directory temp;
  late String baseDir;
  late String targetDir;

  setUpAll(() async {
    final hiveDir = Directory.systemTemp.createTempSync('local_mux_hive_');
    Hive.init(hiveDir.path);
    GStorage.setting = await Hive.openBox('setting');
  });

  setUp(() {
    temp = Directory.systemTemp.createTempSync('local_mux_test_');
    baseDir = p.join(temp.path, 'mux');
    targetDir = p.join(temp.path, 'target');
    Directory(targetDir).createSync(recursive: true);
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('完整流程：预检→入队→合并→校验→保存→清理暂存并持久化', () async {
    final entryDir = p.join(temp.path, 'entries', 'e1');
    final entry = makeEntry(entryDir: entryDir, title: '标题', part: 'P1');
    writeSource(entry);
    writeEntryJson(entry);
    final subtitle = File(p.join(entryDir, 'danmaku.pb'))
      ..writeAsStringSync('dm');
    final index = File(p.join(entryDir, '80', 'index.json'))
      ..writeAsStringSync('{}');

    final engine = FakeMuxEngine();
    final saver = makeDartSaver(targetDir);
    final service = makeService(baseDir: baseDir, engine: engine, saver: saver);
    await service.start();

    final plan = await service.buildPreflight([entry]);
    expect(plan.totalCount, 1);
    expect(plan.mergeCount, 1);
    expect(plan.skippedCount, 0);
    expect(plan.sourceBytes, 150);
    expect(plan.items.single.baseName, '标题 - P1');
    expect(plan.peakBytes, 150 * 2 + kMuxSafetyMarginBytes);

    final result = await service.enqueueBatch(plan: plan);
    expect(result.ok, isTrue);
    expect(result.enqueued, hasLength(1));
    await service.waitUntilIdle();

    final job = result.enqueued.single;
    expect(job.status, MuxJobStatus.done);
    expect(job.skipped, isFalse);
    expect(job.container, 'mp4');
    expect(job.savedName, '标题 - P1.mp4');
    expect(job.errorCode, isNull);
    expect(job.attempts, 1);

    final saved = File(p.join(targetDir, '标题 - P1.mp4'));
    expect(saved.existsSync(), isTrue);
    expect(saved.readAsStringSync(), startsWith('muxed:mp4:100,50,'));

    // 原分片/弹幕/index/entry 永远保留。
    expect(File(videoPathOf(entry)).lengthSync(), 100);
    expect(File(audioPathOf(entry)).lengthSync(), 50);
    expect(subtitle.existsSync(), isTrue);
    expect(index.existsSync(), isTrue);
    expect(File(p.join(entryDir, 'entry.json')).existsSync(), isTrue);

    // 暂存目录是任务自有路径，完成后清理。
    expect(Directory(p.join(baseDir, 'staging', job.id)).existsSync(), isFalse);
    // 不产生残留 .part。
    expect(
      Directory(targetDir).listSync().where((e) => e.path.endsWith('.part')),
      isEmpty,
    );

    // 引擎输入为双轨，视频轨在前。
    expect(engine.calls, hasLength(1));
    expect(engine.calls.single.inputPaths, [
      videoPathOf(entry),
      audioPathOf(entry),
    ]);
    expect(engine.calls.single.container, 'mp4');

    // jobs.json 持久化。
    final jobsFile = File(p.join(baseDir, 'jobs.json'));
    expect(jobsFile.existsSync(), isTrue);
    final snapshot =
        jsonDecode(jobsFile.readAsStringSync()) as Map<String, dynamic>;
    expect((snapshot['jobs'] as List).single['status'], 'done');
    expect((snapshot['jobs'] as List).single['savedName'], '标题 - P1.mp4');
  });

  test('自动触发：_completeDownload 回调同步标记 muxPending 并入队，不阻塞后续', () async {
    final entryDir = p.join(temp.path, 'entries', 'auto');
    final entry = makeEntry(entryDir: entryDir, title: '自动合并');
    writeSource(entry);
    writeEntryJson(entry);

    final engine = FakeMuxEngine(gate: Completer<void>());
    final saver = makeDartSaver(targetDir);
    final service = makeService(baseDir: baseDir, engine: engine, saver: saver);
    await service.start();

    final ds = RecordingDownloadService();
    ds.initDownloadList();
    await ds.waitForInitialization;
    ds.downloadList.add(entry);
    service.attach(ds);

    final callback = ds.localMuxAutoEnqueue!;
    final stopwatch = Stopwatch()..start();
    final handled = callback(entry);
    stopwatch.stop();
    expect(handled, isTrue);
    expect(entry.muxPending, isTrue);
    expect(stopwatch.elapsedMilliseconds, lessThan(500));
    expect(service.jobs, hasLength(1));
    expect(service.jobs.single.auto, isTrue);
    expect(jsonEncode(entry.toJson()), contains('"mux_pending":true'));

    await _waitFor(() => engine.calls.isNotEmpty);
    expect(service.jobs.single.status, MuxJobStatus.muxing);
    engine.gate!.complete();
    await service.waitUntilIdle();
    expect(service.jobs.single.status, MuxJobStatus.done);
    expect(entry.muxPending, isFalse);
    expect(ds.pendingWrites, greaterThanOrEqualTo(1));
    expect(File(p.join(targetDir, '自动合并.mp4')).existsSync(), isTrue);
  });

  test('全局单并发：第一项合并中，第二项保持排队；完成后顺序处理', () async {
    final e1 = makeEntry(entryDir: p.join(temp.path, 'e1'), title: '第一');
    final e2 = makeEntry(entryDir: p.join(temp.path, 'e2'), title: '第二');
    writeSource(e1);
    writeSource(e2);
    final engine = FakeMuxEngine(gate: Completer<void>());
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final plan = await service.buildPreflight([e1, e2]);
    final result = await service.enqueueBatch(plan: plan);
    expect(result.enqueued, hasLength(2));
    final job1 = result.enqueued[0];
    final job2 = result.enqueued[1];

    await _waitFor(
      () => job1.status == MuxJobStatus.muxing && engine.calls.isNotEmpty,
    );
    expect(engine.calls, hasLength(1));
    expect(engine.maxConcurrent, 1);
    expect(job2.status, MuxJobStatus.queued);

    engine.gate!.complete();
    await service.waitUntilIdle();
    expect(job1.status, MuxJobStatus.done);
    expect(job2.status, MuxJobStatus.done);
    expect(engine.maxConcurrent, 1);
    expect(engine.calls.map((c) => c.inputPaths.first), [
      videoPathOf(e1),
      videoPathOf(e2),
    ]);
  });

  test('重复入队去重与一次性 batch id', () async {
    final entry = makeEntry(entryDir: p.join(temp.path, 'e'), title: '去重');
    writeSource(entry);
    final engine = FakeMuxEngine(gate: Completer<void>());
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);

    final first = await service.enqueueBatch(plan: plan, batchId: 'batch-1');
    expect(first.ok, isTrue);
    expect(first.enqueued, hasLength(1));
    expect(first.batchId, 'batch-1');

    final second = await service.enqueueBatch(plan: plan, batchId: 'batch-2');
    expect(second.ok, isTrue);
    expect(second.enqueued, isEmpty);
    expect(second.deduped, hasLength(1));
    expect(service.jobs, hasLength(1));

    final reused = await service.enqueueBatch(plan: plan, batchId: 'batch-1');
    expect(reused.ok, isFalse);
    expect(reused.errorCode, 'duplicateBatch');
    expect(service.jobs, hasLength(1));

    engine.gate!.complete();
    await service.waitUntilIdle();

    final again = await service.enqueueBatch(plan: plan);
    expect(again.ok, isTrue);
    expect(again.enqueued, hasLength(1));
    await service.waitUntilIdle();
    expect(service.jobs, hasLength(2));
  });

  test(
    '取消运行中任务：只删除自有 staging/.part，源分片/字幕/弹幕/成品/entry 不变，不调用 deleteDownload',
    () async {
      final entryDir = p.join(temp.path, 'entries', 'cancel');
      final entry = makeEntry(entryDir: entryDir, title: '取消测试');
      writeSource(entry);
      entry.muxPending = true;
      writeEntryJson(entry);
      final danmaku = File(p.join(entryDir, 'danmaku.pb'))
        ..writeAsBytesSync([1, 2, 3]);
      final subtitleDir = Directory(p.join(entryDir, 'subtitles'))
        ..createSync();
      final subtitle = File(p.join(subtitleDir.path, 'zh.subtitle'))
        ..writeAsStringSync('sub');
      final existingResult = File(p.join(targetDir, '已有成品.mp4'))
        ..writeAsStringSync('keep');
      final outside = File(p.join(baseDir, 'staging', 'other-job', 'keep.bin'))
        ..createSync(recursive: true)
        ..writeAsStringSync('outside');

      final started = Completer<void>();
      final engine = FakeMuxEngine(
        muxHandler: (call, onProgress, isCancelled) async {
          File(call.outputPath).writeAsStringSync('partial');
          if (!started.isCompleted) started.complete();
          while (isCancelled?.call() != true) {
            await Future<void>.delayed(const Duration(milliseconds: 5));
          }
          throw const MuxException('cancelled', '已取消');
        },
      );
      final service = makeService(
        baseDir: baseDir,
        engine: engine,
        saver: makeDartSaver(targetDir),
      );
      await service.start();

      final plan = await service.buildPreflight([entry]);
      final result = await service.enqueueBatch(plan: plan);
      final job = result.enqueued.single;
      await started.future;
      expect(job.status, MuxJobStatus.muxing);
      final stagingDir = Directory(p.join(baseDir, 'staging', job.id));
      expect(File('${job.stagingPath}.part').existsSync(), isTrue);

      // 任务运行中绑定 DownloadService（模拟 App 正常启动后绑定），
      // muxPending 用于验证取消终态会清回 false。
      entry.muxPending = true;
      final ds = RecordingDownloadService();
      ds.initDownloadList();
      await ds.waitForInitialization;
      ds.downloadList.add(entry);
      service.attach(ds);
      await Future<void>.delayed(const Duration(milliseconds: 5));

      await service.cancelJob(job.id);

      expect(job.status, MuxJobStatus.canceled);
      expect(job.errorCode, 'canceled');
      expect(stagingDir.existsSync(), isFalse);
      expect(File('${job.stagingPath}.part').existsSync(), isFalse);

      expect(outside.readAsStringSync(), 'outside');
      expect(File(videoPathOf(entry)).lengthSync(), 100);
      expect(File(audioPathOf(entry)).lengthSync(), 50);
      expect(danmaku.readAsBytesSync(), [1, 2, 3]);
      expect(subtitle.readAsStringSync(), 'sub');
      expect(existingResult.readAsStringSync(), 'keep');
      expect(File(p.join(entryDir, 'entry.json')).existsSync(), isTrue);
      expect(entry.muxPending, isFalse);
      expect(ds.deleteDownloadCalls, 0);
      expect(ds.deletePageCalls, 0);
      expect(job.attempts, 1);
    },
  );

  test('重名策略端到端：自动重命名 (2)、跳过、覆盖', () async {
    final entry = makeEntry(
      entryDir: p.join(temp.path, 'conflict'),
      title: '冲突',
    );
    writeSource(entry);
    final old = File(p.join(targetDir, '冲突.mp4'))..writeAsStringSync('old');
    final engine = FakeMuxEngine();
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);

    final renamed = await service.enqueueBatch(
      plan: plan,
      conflictPolicy: MuxConflictPolicy.rename,
    );
    await service.waitUntilIdle();
    expect(renamed.enqueued.single.savedName, '冲突 (2).mp4');
    expect(old.readAsStringSync(), 'old');
    expect(File(p.join(targetDir, '冲突 (2).mp4')).existsSync(), isTrue);

    final skipped = await service.enqueueBatch(
      plan: plan,
      conflictPolicy: MuxConflictPolicy.skip,
    );
    await service.waitUntilIdle();
    final skippedJob = skipped.enqueued.single;
    expect(skippedJob.status, MuxJobStatus.done);
    expect(skippedJob.skipped, isTrue);
    expect(skippedJob.savedName, '冲突.mp4');
    expect(skippedJob.errorMessage, contains('跳过'));
    expect(old.readAsStringSync(), 'old');

    final overwritten = await service.enqueueBatch(
      plan: plan,
      conflictPolicy: MuxConflictPolicy.overwrite,
    );
    await service.waitUntilIdle();
    final overwrittenJob = overwritten.enqueued.single;
    expect(overwrittenJob.status, MuxJobStatus.done);
    expect(overwrittenJob.skipped, isFalse);
    expect(overwrittenJob.savedName, '冲突.mp4');
    expect(old.readAsStringSync(), startsWith('muxed:mp4:100,50,'));
  });

  test('源分片在入队后被外部修改：指纹不匹配拒绝并用旧数据，源文件保留', () async {
    final entry = makeEntry(
      entryDir: p.join(temp.path, 'changed'),
      title: '外部修改',
    );
    writeSource(entry);
    final engine = FakeMuxEngine(gate: Completer<void>());
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    final result = await service.enqueueBatch(plan: plan);
    final job = result.enqueued.single;
    File(videoPathOf(entry)).writeAsBytesSync(List<int>.filled(120, 0x43));
    engine.gate!.complete();
    await service.waitUntilIdle();

    expect(job.status, MuxJobStatus.failed);
    expect(job.errorCode, 'sourceChanged');
    expect(File(videoPathOf(entry)).lengthSync(), 120);
    expect(File(p.join(targetDir, '外部修改.mp4')).existsSync(), isFalse);
    expect(Directory(p.join(baseDir, 'staging', job.id)).existsSync(), isFalse);
  });

  test('重启恢复：muxing 任务回到队列重做并成功', () async {
    final entry = makeEntry(
      entryDir: p.join(temp.path, 'recover'),
      title: '恢复',
    );
    writeSource(entry);
    final gate = Completer<void>();
    final engine1 = FakeMuxEngine(gate: gate);
    final service1 = makeService(
      baseDir: baseDir,
      engine: engine1,
      saver: makeDartSaver(targetDir),
    );
    await service1.start();
    final plan = await service1.buildPreflight([entry]);
    final result = await service1.enqueueBatch(plan: plan);
    final job = result.enqueued.single;
    await _waitFor(() {
      if (job.status != MuxJobStatus.muxing) return false;
      try {
        final raw =
            jsonDecode(File(p.join(baseDir, 'jobs.json')).readAsStringSync())
                as Map<String, dynamic>;
        final stored = raw['jobs'] as List?;
        return stored != null &&
            stored.isNotEmpty &&
            (stored.first as Map)['status'] == 'muxing';
      } catch (_) {
        return false;
      }
    });

    final engine2 = FakeMuxEngine();
    final service2 = makeService(
      baseDir: baseDir,
      engine: engine2,
      saver: makeDartSaver(targetDir),
    );
    await service2.start();
    await service2.waitUntilIdle();

    final recovered = service2.jobById(job.id)!;
    expect(recovered.status, MuxJobStatus.done);
    expect(recovered.savedName, '恢复.mp4');
    expect(File(p.join(targetDir, '恢复.mp4')).existsSync(), isTrue);
    expect(gate.isCompleted, isFalse);
  });

  test('重启恢复：publishing 任务回到 ready 后继续发布', () async {
    final entry = makeEntry(entryDir: p.join(temp.path, 'pub'), title: '发布恢复');
    writeSource(entry);
    final job = buildReadyJob(
      baseDir: baseDir,
      targetDir: targetDir,
      entry: entry,
      id: 'pub-job',
      status: MuxJobStatus.publishing,
      stagingContent: 'staged-output',
    );
    File(p.join(baseDir, 'jobs.json')).writeAsStringSync(
      jsonEncode({
        'version': 1,
        'jobs': [job.toJson()],
        'batches': [],
      }),
    );
    final service = makeService(
      baseDir: baseDir,
      engine: FakeMuxEngine(),
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    await service.waitUntilIdle();
    final recovered = service.jobById('pub-job')!;
    expect(recovered.status, MuxJobStatus.done);
    expect(recovered.savedName, '发布恢复.mp4');
    final saved = File(p.join(targetDir, '发布恢复.mp4'));
    expect(saved.readAsStringSync(), 'staged-output');
    expect(
      Directory(p.join(baseDir, 'staging', 'pub-job')).existsSync(),
      isFalse,
    );
  });

  test('重启恢复：ready 的 staging 遇到 m4s 外部修改被拒绝并清理', () async {
    final entry = makeEntry(entryDir: p.join(temp.path, 'stale'), title: '旧暂存');
    writeSource(entry);
    final job = buildReadyJob(
      baseDir: baseDir,
      targetDir: targetDir,
      entry: entry,
      id: 'ready-job',
      status: MuxJobStatus.ready,
      stagingContent: 'old-staged-output',
    );
    File(p.join(baseDir, 'jobs.json')).writeAsStringSync(
      jsonEncode({
        'version': 1,
        'jobs': [job.toJson()],
        'batches': [],
      }),
    );
    File(videoPathOf(entry)).writeAsBytesSync(List<int>.filled(150, 0x44));

    final service = makeService(
      baseDir: baseDir,
      engine: FakeMuxEngine(),
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    await service.waitUntilIdle();
    final recovered = service.jobById('ready-job')!;
    expect(recovered.status, MuxJobStatus.failed);
    expect(recovered.errorCode, 'verifyFailed');
    expect(recovered.errorMessage, contains('重新合并'));
    expect(
      Directory(p.join(baseDir, 'staging', 'ready-job')).existsSync(),
      isFalse,
    );
    expect(File(p.join(targetDir, '旧暂存.mp4')).existsSync(), isFalse);
    expect(File(videoPathOf(entry)).lengthSync(), 150);
  });

  test('磁盘不足预检：拒绝入队且不创建任务', () async {
    final entry = makeEntry(entryDir: p.join(temp.path, 'disk'), title: '空间');
    writeSource(entry);
    final service = makeService(
      baseDir: baseDir,
      engine: FakeMuxEngine(),
      saver: makeDartSaver(
        targetDir,
        diskProbe: const StaticDiskSpaceProbe(fallback: kTestHugeDisk),
      ),
      diskFreeBytes: 200,
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    final loc = await service.defaultLocation();
    final assessment = await service.assessForPlan(plan, loc);
    expect(assessment.ok, isFalse);
    expect(assessment.errorCode, 'insufficientSpace');
    expect(assessment.errorMessage, contains('存储空间不足'));

    final result = await service.enqueueBatch(plan: plan, location: loc);
    expect(result.ok, isFalse);
    expect(result.errorCode, 'insufficientSpace');
    expect(result.enqueued, isEmpty);
    expect(service.jobs, isEmpty);
    expect(File(p.join(targetDir, '空间.mp4')).existsSync(), isFalse);
  });

  test('目标卷不可写（Windows 路径为文件）在预检阶段拒绝', () async {
    final entry = makeEntry(entryDir: p.join(temp.path, 'bad'), title: '不可写');
    writeSource(entry);
    final blocker = File(p.join(temp.path, 'blocker'))..writeAsStringSync('x');
    final service = makeService(
      baseDir: baseDir,
      engine: FakeMuxEngine(),
      saver: makeDartSaver(blocker.path),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    final loc = await service.defaultLocation();
    final assessment = await service.assessForPlan(plan, loc);
    expect(assessment.ok, isFalse);
    expect(assessment.errorCode, 'targetNotWritable');
    expect(assessment.target.available, isFalse);
    final result = await service.enqueueBatch(plan: plan, location: loc);
    expect(result.ok, isFalse);
    expect(result.errorCode, 'targetNotWritable');
    expect(service.jobs, isEmpty);
  });

  test('Windows 目标被占用：发布失败 targetLocked，清理 .part 且保留源与 staging 释放', () async {
    final entry = makeEntry(entryDir: p.join(temp.path, 'locked'), title: '占用');
    writeSource(entry);
    File(p.join(targetDir, '占用.mp4')).writeAsStringSync('old');
    final saver = makeDartSaver(
      targetDir,
      renameFile: (source, dest) async {
        throw FileSystemException(
          'sharing violation',
          dest,
          const OSError('sharing violation', 32),
        );
      },
    );
    final service = makeService(
      baseDir: baseDir,
      engine: FakeMuxEngine(),
      saver: saver,
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    final result = await service.enqueueBatch(plan: plan);
    await service.waitUntilIdle();
    final job = result.enqueued.single;
    expect(job.status, MuxJobStatus.failed);
    expect(job.errorCode, 'targetLocked');
    expect(job.errorMessage, contains('占用'));
    expect(File(videoPathOf(entry)).lengthSync(), 100);
    expect(File(audioPathOf(entry)).lengthSync(), 50);
    expect(Directory(p.join(baseDir, 'staging', job.id)).existsSync(), isFalse);
    expect(
      Directory(targetDir).listSync().where((e) => e.path.endsWith('.part')),
      isEmpty,
    );
  });

  test('audioOnly：跳过合并但导出音频（flac），输入为单文件', () async {
    final entry = makeEntry(
      entryDir: p.join(temp.path, 'audio'),
      title: '纯音频',
      audioOnly: true,
    );
    writeSource(entry, createAudio: false);
    final engine = FakeMuxEngine()
      ..sourceVideoProbe = const MuxProbeResult(
        hasVideo: false,
        hasAudio: true,
        audioCodecs: ['flac'],
      )
      ..outputProbe = const MuxProbeResult(
        hasVideo: false,
        hasAudio: true,
        audioCodecs: ['flac'],
      );
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    expect(plan.mergeCount, 0);
    expect(plan.audioCount, 1);
    expect(plan.skippedCount, 0);
    expect(plan.items.single.kind, MuxJobKind.audioExport);
    expect(plan.items.single.reason, isNull);

    final result = await service.enqueueBatch(plan: plan);
    await service.waitUntilIdle();
    final job = result.enqueued.single;
    expect(job.kind, MuxJobKind.audioExport);
    expect(job.status, MuxJobStatus.done);
    expect(job.container, 'flac');
    expect(job.savedName, '纯音频.flac');
    expect(job.skipped, isFalse);
    expect(engine.calls.single.inputPaths, [videoPathOf(entry)]);
    expect(File(p.join(targetDir, '纯音频.flac')).existsSync(), isTrue);
    expect(File(videoPathOf(entry)).lengthSync(), 100);
    expect(entry.audioOnly, isTrue);
    expect(entry.hasDashAudio, isTrue);
    expect(entry.typeTag, '80');
  });

  test('不可合并矩阵：Type1/无独立音轨/缺分片/0字节 均跳过并给出原因', () async {
    final type1 = makeEntry(
      entryDir: p.join(temp.path, 't1'),
      title: '单文件',
      mediaType: 1,
    );
    Directory(p.join(type1.entryDirPath, '80')).createSync(recursive: true);
    File(p.join(type1.entryDirPath, '80', '0.mp4')).writeAsBytesSync([1, 2, 3]);

    final noAudio = makeEntry(
      entryDir: p.join(temp.path, 'na'),
      title: '仅视频',
      hasDashAudio: false,
    );
    writeSource(noAudio, createAudio: false);

    final missingAudio = makeEntry(
      entryDir: p.join(temp.path, 'ma'),
      title: '缺音频',
    );
    writeSource(missingAudio, createAudio: false);

    final emptyAudio = makeEntry(
      entryDir: p.join(temp.path, 'ea'),
      title: '空音频',
    );
    writeSource(emptyAudio, audio: const []);

    final emptyVideo = makeEntry(
      entryDir: p.join(temp.path, 'ev'),
      title: '空视频',
    );
    writeSource(emptyVideo, video: const []);

    final notCompleted = makeEntry(
      entryDir: p.join(temp.path, 'nc'),
      title: '未完成',
      isCompleted: false,
    );
    writeSource(notCompleted);

    final engine = FakeMuxEngine();
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final plan = await service.buildPreflight([
      type1,
      noAudio,
      missingAudio,
      emptyAudio,
      emptyVideo,
      notCompleted,
    ]);
    expect(plan.eligibleCount, 0);
    expect(plan.skippedCount, 6);
    final reasons = {
      for (final item in plan.items) item.entry.title: item.reason,
    };
    expect(reasons['单文件'], MuxIneligibleReason.type1SingleFile);
    expect(reasons['仅视频'], MuxIneligibleReason.noDashAudio);
    expect(reasons['缺音频'], MuxIneligibleReason.audioMissing);
    expect(reasons['空音频'], MuxIneligibleReason.audioEmpty);
    expect(reasons['空视频'], MuxIneligibleReason.videoEmpty);
    expect(reasons['未完成'], MuxIneligibleReason.notCompleted);
    expect(
      MuxIneligibleReason.type1SingleFile.message,
      contains('已是单文件 MP4，无需合并'),
    );
    expect(MuxIneligibleReason.noDashAudio.message, contains('不冒充音画合并'));
    expect(MuxIneligibleReason.audioMissing.message, contains('重新缓存'));

    final result = await service.enqueueBatch(plan: plan);
    expect(result.ok, isFalse);
    expect(result.errorCode, 'nothingToSave');
    expect(service.jobs, isEmpty);
    expect(engine.calls, isEmpty);

    expect(type1.mediaType, 1);
    expect(noAudio.hasDashAudio, isFalse);
    expect(type1.typeTag, '80');
  });

  test('合并失败回退另一容器：尽量 MP4 但 MP4 失败后改用 MKV', () async {
    final entry = makeEntry(
      entryDir: p.join(temp.path, 'fallback'),
      title: '回退',
    );
    writeSource(entry);
    final engine = FakeMuxEngine(failContainers: const ['mp4']);
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    final result = await service.enqueueBatch(
      plan: plan,
      containerStrategy: MuxContainerStrategy.preferMp4,
    );
    await service.waitUntilIdle();
    final job = result.enqueued.single;
    expect(job.status, MuxJobStatus.done);
    expect(job.container, 'mkv');
    expect(job.savedName, '回退.mkv');
    expect(job.attempts, 2);
    expect(engine.calls.map((c) => c.container), ['mp4', 'mkv']);
    expect(job.fallbackUsed, isTrue);
    expect(job.failedContainers, ['mp4']);
    expect(muxFallbackNotice(job), '原选择的 MP4 容器合并失败，已自动改用 MKV 容器并保存为 .mkv');
    expect(File(p.join(targetDir, '回退.mkv')).existsSync(), isTrue);

    // 回退信息持久化，重启/界面重读后仍能提示，不会静默换容器。
    final raw = jsonDecode(
      File(p.join(baseDir, 'jobs.json')).readAsStringSync(),
    ) as Map<String, dynamic>;
    final stored = MuxJob.fromJson(
      ((raw['jobs'] as List).single as Map).cast<String, dynamic>(),
    );
    expect(stored.fallbackUsed, isTrue);
    expect(stored.failedContainers, ['mp4']);
    expect(stored.container, 'mkv');
    expect(muxFallbackNotice(stored), muxFallbackNotice(job));
  });

  test('auto 推荐容器失败后自动回退也记录并提示：MP4→MKV', () async {
    final entry = makeEntry(
      entryDir: p.join(temp.path, 'auto-fallback'),
      title: '自动回退',
    );
    writeSource(entry);
    final engine = FakeMuxEngine(failContainers: const ['mp4']);
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    final result = await service.enqueueBatch(
      plan: plan,
      containerStrategy: MuxContainerStrategy.auto,
    );
    await service.waitUntilIdle();
    final job = result.enqueued.single;
    expect(job.status, MuxJobStatus.done);
    expect(job.container, 'mkv');
    expect(job.savedName, '自动回退.mkv');
    expect(job.attempts, 2);
    expect(engine.calls.map((c) => c.container), ['mp4', 'mkv']);
    expect(job.fallbackUsed, isTrue);
    expect(job.failedContainers, ['mp4']);
    expect(muxFallbackNotice(job), '原选择的 MP4 容器合并失败，已自动改用 MKV 容器并保存为 .mkv');
  });

  test('Android <=28 权限永久拒绝：保留任务与暂存，授权后重试无需重新合并', () async {
    final entry = makeEntry(
      entryDir: p.join(temp.path, 'android'),
      title: '权限',
    );
    writeSource(entry);
    final bridge = _FakeAndroidBridge()
      ..sdk = 28
      ..legacy = MuxPermissionState.permanentlyDenied
      ..requestResult = MuxPermissionState.permanentlyDenied;
    final engine = FakeMuxEngine();
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: AndroidMuxSaver(bridge: bridge),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    final result = await service.enqueueBatch(plan: plan);
    await service.waitUntilIdle();
    final job = result.enqueued.single;
    expect(job.status, MuxJobStatus.needsPermission);
    expect(job.errorCode, 'permissionPermanentlyDenied');
    expect(job.errorMessage, contains('系统设置'));
    expect(File(job.stagingPath).existsSync(), isTrue);
    expect(bridge.requestCalls, 0);
    expect(engine.calls, hasLength(1));

    bridge.legacy = MuxPermissionState.granted;
    bridge.downloadsResult = {
      'status': 'saved',
      'savedName': '权限.mp4',
      'savedPath': 'content://downloads/9',
    };
    await service.retryJob(job.id);
    await service.waitUntilIdle();
    expect(job.status, MuxJobStatus.done);
    expect(job.savedName, '权限.mp4');
    expect(engine.calls, hasLength(1));
    expect(Directory(p.join(baseDir, 'staging', job.id)).existsSync(), isFalse);
    expect(File(videoPathOf(entry)).lengthSync(), 100);
  });

  test('Android 29+ 无权限也可保存；SAF 撤销进入 needsPermission', () async {
    final entry = makeEntry(
      entryDir: p.join(temp.path, 'android29'),
      title: '新系统',
    );
    writeSource(entry);
    final bridge = _FakeAndroidBridge()
      ..sdk = 30
      ..legacy = MuxPermissionState.permanentlyDenied
      ..downloadsResult = {
        'status': 'saved',
        'savedName': '新系统.mp4',
        'savedPath': 'content://downloads/42',
      };
    final engine = FakeMuxEngine();
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: AndroidMuxSaver(bridge: bridge),
    );
    await service.start();
    final plan = await service.buildPreflight([entry]);
    final r1 = await service.enqueueBatch(plan: plan);
    await service.waitUntilIdle();
    expect(r1.enqueued.single.status, MuxJobStatus.done);
    expect(bridge.legacyChecks, 0);

    bridge.sdk = 28;
    bridge.legacy = MuxPermissionState.granted;
    final treeLoc = MuxSaveLocation(
      id: 'tree:content://tree/pili',
      kind: 'tree',
      description: '已选目录：Pili',
      path: 'content://tree/pili',
      userPicked: true,
    );
    bridge.tree = {
      'present': true,
      'valid': false,
      'uri': 'content://tree/pili',
    };
    final entry2 = makeEntry(entryDir: p.join(temp.path, 'saf'), title: 'SAF');
    writeSource(entry2);
    final plan2 = await service.buildPreflight([entry2]);
    final r2 = await service.enqueueBatch(plan: plan2, location: treeLoc);
    await service.waitUntilIdle();
    final safJob = r2.enqueued.single;
    expect(safJob.status, MuxJobStatus.needsPermission);
    expect(safJob.errorCode, 'safPermissionRevoked');
    expect(File(safJob.stagingPath).existsSync(), isTrue);
    expect(File(videoPathOf(entry2)).lengthSync(), 100);
  });

  test('删除缓存与运行中任务并发：先取消并等待释放，再删除目录', () async {
    final downloadRoot = p.join(temp.path, 'downloads');
    Directory(downloadRoot).createSync(recursive: true);
    downloadPath = downloadRoot;
    final entryDir = p.join(downloadRoot, '123', 'c_456');
    final entry = makeEntry(entryDir: entryDir, title: '删除并发');
    writeSource(entry);
    final danmaku = File(p.join(entryDir, 'danmaku.pb'))
      ..writeAsStringSync('dm');

    final started = Completer<void>();
    var sawCancel = false;
    final engine = FakeMuxEngine(
      muxHandler: (call, onProgress, isCancelled) async {
        File(call.outputPath).writeAsStringSync('part');
        if (!started.isCompleted) started.complete();
        while (isCancelled?.call() != true) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        sawCancel = true;
        throw const MuxException('cancelled', '已取消');
      },
    );
    final service = makeService(
      baseDir: baseDir,
      engine: engine,
      saver: makeDartSaver(targetDir),
    );
    await service.start();
    final ds = DownloadService();
    ds.initDownloadList();
    await ds.waitForInitialization;
    service.attach(ds);

    final plan = await service.buildPreflight([entry]);
    final result = await service.enqueueBatch(plan: plan);
    final job = result.enqueued.single;
    await started.future;
    expect(job.status, MuxJobStatus.muxing);
    expect(danmaku.existsSync(), isTrue);

    await ds.deleteDownload(
      entry: entry,
      removeList: false,
      removeQueue: false,
      refresh: false,
      downloadNext: false,
    );

    expect(sawCancel, isTrue);
    expect(job.status, MuxJobStatus.canceled);
    expect(Directory(entryDir).existsSync(), isFalse);
    expect(Directory(p.join(baseDir, 'staging', job.id)).existsSync(), isFalse);
    expect(File(p.join(targetDir, '删除并发.mp4')).existsSync(), isFalse);
  });
}

MuxJob buildReadyJob({
  required String baseDir,
  required String targetDir,
  required BiliDownloadEntryInfo entry,
  required String id,
  required MuxJobStatus status,
  required String stagingContent,
}) {
  final info = inspectMuxEntrySync(entry);
  final stagingPath = p.join(baseDir, 'staging', id, 'output.mp4');
  File(stagingPath)
    ..createSync(recursive: true)
    ..writeAsStringSync(stagingContent);
  final loc = MuxSaveLocation(
    id: 'default',
    kind: 'directory',
    description: '下载/PiliPlus',
    path: targetDir,
  );
  return MuxJob(
    id: id,
    batchId: 'batch-$id',
    entryKey: info.entryKey,
    entryDir: entry.entryDirPath,
    typeTag: entry.typeTag,
    title: entry.title,
    baseName: entry.title,
    kind: MuxJobKind.merge,
    videoPath: info.videoPath,
    audioPath: info.audioPath,
    videoSize: info.videoSize,
    videoMtimeMs: info.videoMtimeMs,
    audioSize: info.audioSize,
    audioMtimeMs: info.audioMtimeMs,
    containerStrategy: MuxContainerStrategy.auto,
    conflictPolicy: MuxConflictPolicy.rename,
    sourceFingerprint: info.entryKey,
    auto: false,
    container: 'mp4',
    stagingPath: stagingPath,
    targetDescription: loc.description,
    locationJson: loc.toJson(),
    status: status,
    progress: 1,
    createdAt: 1,
    updatedAt: 1,
  );
}
