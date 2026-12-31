import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/pages/common/multi_select/base.dart';
import 'package:PiliPlus/pages/download/downloading/view.dart';
import 'package:PiliPlus/pages/download/mux/mux_entry_actions.dart';
import 'package:PiliPlus/pages/download/mux/mux_entry_badge.dart';
import 'package:PiliPlus/pages/download/mux/mux_preflight_dialog.dart';
import 'package:PiliPlus/pages/download/mux/mux_task_bar.dart';
import 'package:PiliPlus/services/download/download_service.dart';
import 'package:PiliPlus/services/mux/local_mux_service.dart';
import 'package:PiliPlus/services/mux/mux_disk.dart';
import 'package:PiliPlus/services/mux/mux_entry_inspector.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../services/download/mux_test_support.dart';

class _StubMuxService extends LocalMuxService {
  _StubMuxService({required super.baseDir, required super.saver})
    : super(engine: null);

  MuxPreflightPlan? plan;
  MuxPreflightAssessment? assessment;
  MuxPickResult pickResult = const MuxPickResult.cancel();
  MuxSaveLocation initialLocation = const MuxSaveLocation(
    id: 'default',
    kind: 'directory',
    description: '下载/PiliPlus',
    path: 'C:/Users/test/Downloads/PiliPlus',
  );

  int enqueueCalls = 0;
  int pickCalls = 0;
  bool settingsOpened = false;
  MuxContainerStrategy? lastStrategy;
  MuxConflictPolicy? lastConflict;
  MuxSaveLocation? lastLocation;

  @override
  void onInit() {
    super.onInit();
  }

  @override
  Future<MuxPreflightPlan> buildPreflight(
    List<BiliDownloadEntryInfo> entries,
  ) async => plan!;

  @override
  Future<MuxSaveLocation> preferredLocation() async => initialLocation;

  @override
  Future<MuxPickResult> pickLocation({String? initialDirectory}) async {
    pickCalls++;
    return pickResult;
  }

  @override
  Future<MuxPreflightAssessment> assessForPlan(
    MuxPreflightPlan plan,
    MuxSaveLocation location,
  ) async => assessment!;

  @override
  Future<bool> openSettings() async {
    settingsOpened = true;
    return true;
  }

  @override
  Future<MuxEnqueueResult> enqueueBatch({
    required MuxPreflightPlan plan,
    MuxContainerStrategy containerStrategy = MuxContainerStrategy.auto,
    MuxConflictPolicy conflictPolicy = MuxConflictPolicy.rename,
    MuxSaveLocation? location,
    String? batchId,
  }) async {
    enqueueCalls++;
    lastStrategy = containerStrategy;
    lastConflict = conflictPolicy;
    lastLocation = location;
    return MuxEnqueueResult(
      ok: true,
      batchId: 'batch-stub',
      enqueued: const [],
      skipped: plan.skippedItems.toList(),
    );
  }
}

class _FakeMultiSelect implements MultiSelectBase {
  final RxInt count = 0.obs;
  @override
  final RxBool enableMultiSelect = true.obs;
  @override
  int get checkedCount => count.value;
  @override
  void onSelect(MultiSelectData item) {}
  @override
  void handleSelect({bool checked = false, bool disableSelect = true}) {}
  @override
  void onRemove() {}
}

class _DownloadServiceStub extends DownloadService {
  @override
  void initDownloadList() {
    waitForInitialization = Future<void>.value();
  }
}

MuxPreflightAssessment _okAssessment(int outputBytes) {
  final peak = outputBytes * 2 + kMuxSafetyMarginBytes;
  return MuxPreflightAssessment(
    space: MuxSpaceReport(
      estimatedOutputBytes: outputBytes,
      stagingRequiredBytes: peak,
      targetRequiredBytes: peak,
      peakBytes: peak,
      stagingFreeBytes: kTestHugeDisk,
      targetFreeBytes: kTestHugeDisk,
      sameVolume: true,
      ok: true,
    ),
    target: const MuxLocationProbe(available: true, freeBytes: kTestHugeDisk),
    permission: MuxPermissionState.granted,
  );
}

MuxPreflightItem _item(
  Directory temp,
  String name, {
  MuxJobKind? kind = MuxJobKind.merge,
  MuxIneligibleReason? reason,
  int sourceBytes = 150,
  String? key,
}) {
  final entry = makeEntry(
    entryDir: p.join(temp.path, 'entries', key ?? name),
    title: name,
  );
  return MuxPreflightItem(
    entry: entry,
    kind: kind,
    facts: const MuxEntryFacts(
      isCompleted: true,
      mediaType: 2,
      audioOnly: false,
      hasDashAudio: true,
      videoExists: true,
      audioExists: true,
      videoSize: 100,
      audioSize: 50,
    ),
    reason: reason,
    entryKey: key ?? 'key-$name',
    baseName: name,
    videoPath: 'v',
    audioPath: kind == MuxJobKind.merge ? 'a' : null,
    sourceBytes: sourceBytes,
  );
}

void main() {
  late Directory temp;
  late _StubMuxService stub;

  setUpAll(() async {
    final hiveDir = Directory.systemTemp.createTempSync('mux_ui_hive_');
    Hive.init(hiveDir.path);
    GStorage.setting = await Hive.openBox('setting');
    GStorage.video = await Hive.openBox('video');
    GStorage.localCache = await Hive.openBox('localCache');
  });

  setUp(() {
    temp = Directory.systemTemp.createTempSync('mux_ui_test_');
    stub = _StubMuxService(
      baseDir: p.join(temp.path, 'mux'),
      saver: DartDirectorySaver(
        platformName: 'windows',
        defaultDirectoryPath: () async => p.join(temp.path, 'target'),
        pickDirectoryPath: () async => null,
        diskProbe: const StaticDiskSpaceProbe(fallback: kTestHugeDisk),
      ),
    );
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> openPreflight(WidgetTester tester, MuxPreflightPlan plan) async {
    stub.plan = plan;
    stub.assessment = _okAssessment(plan.estimatedOutputBytes);
    final results = <MuxEnqueueResult?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const Key('open-dialog'),
              onPressed: () async {
                final r = await showDialog<MuxEnqueueResult>(
                  context: context,
                  barrierDismissible: false,
                  builder: (_) => MuxPreflightDialog(
                    service: stub,
                    plan: plan,
                    initialLocation: stub.initialLocation,
                  ),
                );
                results.add(r);
              },
              child: const Text('打开预检'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-dialog')));
    await tester.pumpAndSettle();
    currentResults = results;
  }

  testWidgets('预检面板显示可合并/跳过计数与不可合并原因，确认后只入队一次', (tester) async {
    final plan = MuxPreflightPlan(
      items: [
        _item(temp, '视频甲', key: 'a'),
        _item(temp, '视频乙', key: 'b'),
        _item(
          temp,
          '仅视频轨',
          kind: null,
          reason: MuxIneligibleReason.noDashAudio,
          sourceBytes: 0,
          key: 'c',
        ),
      ],
    );
    await openPreflight(tester, plan);

    expect(find.text('可合并 2 项'), findsOneWidget);
    expect(find.text('跳过 1 项'), findsOneWidget);
    expect(find.textContaining('不冒充音画合并'), findsOneWidget);
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('mux-confirm')),
    );
    expect(confirm.onPressed, isNotNull);

    await tester.tap(find.byKey(const Key('mux-confirm')));
    await tester.pumpAndSettle();
    expect(stub.enqueueCalls, 1);
    expect(stub.lastStrategy, MuxContainerStrategy.auto);
    expect(stub.lastConflict, MuxConflictPolicy.rename);
    expect(find.text('可合并 2 项'), findsNothing);
    expect(currentResults.single, isNotNull);
    expect(currentResults.single!.ok, isTrue);
  });

  testWidgets('全部不可合并时确认按钮禁用并展示原因', (tester) async {
    final plan = MuxPreflightPlan(
      items: [
        _item(
          temp,
          '单文件',
          kind: null,
          reason: MuxIneligibleReason.type1SingleFile,
          sourceBytes: 0,
        ),
        _item(
          temp,
          '缺音频',
          kind: null,
          reason: MuxIneligibleReason.audioMissing,
          sourceBytes: 0,
        ),
      ],
    );
    await openPreflight(tester, plan);
    expect(find.text('可合并 0 项'), findsOneWidget);
    expect(find.textContaining('已是单文件 MP4，无需合并'), findsOneWidget);
    expect(find.textContaining('缺少音频分片'), findsOneWidget);
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('mux-confirm')),
    );
    expect(confirm.onPressed, isNull);
    await tester.tap(find.byKey(const Key('mux-confirm')), warnIfMissed: false);
    await tester.pump();
    expect(stub.enqueueCalls, 0);
  });

  testWidgets('超过大数量/大占用时二次确认，取消则不创建任务', (tester) async {
    final plan = MuxPreflightPlan(
      items: [for (var i = 0; i < 51; i++) _item(temp, '项目$i', key: 'k$i')],
    );
    expect(plan.needsLargeConfirm, isTrue);
    await openPreflight(tester, plan);
    await tester.tap(find.byKey(const Key('mux-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('确认保存大量缓存？'), findsOneWidget);
    expect(stub.enqueueCalls, 0);

    // 取消二次确认：不创建任务。
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    expect(find.text('确认保存大量缓存？'), findsNothing);
    expect(stub.enqueueCalls, 0);

    // 再次确认并继续。
    await tester.tap(find.byKey(const Key('mux-confirm')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('mux-large-confirm')));
    await tester.pumpAndSettle();
    expect(stub.enqueueCalls, 1);
    expect(currentResults.single, isNotNull);
  });

  testWidgets('选择覆盖策略需二次确认', (tester) async {
    final plan = MuxPreflightPlan(items: [_item(temp, '覆盖测试', key: 'o')]);
    await openPreflight(tester, plan);
    await tester.tap(find.text('覆盖（需确认）'));
    await tester.pump();
    await tester.tap(find.byKey(const Key('mux-confirm')));
    await tester.pumpAndSettle();
    expect(find.text('确认覆盖同名文件？'), findsOneWidget);
    expect(stub.enqueueCalls, 0);
    await tester.tap(find.byKey(const Key('mux-overwrite-confirm')));
    await tester.pumpAndSettle();
    expect(stub.enqueueCalls, 1);
    expect(stub.lastConflict, MuxConflictPolicy.overwrite);
  });

  testWidgets('预检面板更换位置时选择器取消不算失败，仍用原位置保存', (tester) async {
    final plan = MuxPreflightPlan(items: [_item(temp, '取消选择', key: 'p')]);
    await openPreflight(tester, plan);
    stub.pickResult = const MuxPickResult.cancel();
    await tester.tap(find.byKey(const Key('mux-change-location')));
    await tester.pumpAndSettle();
    expect(stub.pickCalls, 1);
    expect(find.text('取消选择'), findsNothing); // 没有错误弹窗
    expect(
      tester.widget<Text>(find.byKey(const Key('mux-location-desc'))).data,
      contains('下载/PiliPlus'),
    );
    final confirm = tester.widget<FilledButton>(
      find.byKey(const Key('mux-confirm')),
    );
    expect(confirm.onPressed, isNotNull);
  });

  testWidgets('预检面板：永久拒绝权限时提示并可去设置', (tester) async {
    final plan = MuxPreflightPlan(items: [_item(temp, '权限', key: 'perm')]);
    stub.plan = plan;
    stub.assessment = MuxPreflightAssessment(
      space: _okAssessment(150).space,
      target: const MuxLocationProbe(available: true),
      permission: MuxPermissionState.permanentlyDenied,
    );
    final results = <MuxEnqueueResult?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              key: const Key('open-dialog'),
              onPressed: () async {
                results.add(
                  await showDialog<MuxEnqueueResult>(
                    context: context,
                    builder: (_) => MuxPreflightDialog(
                      service: stub,
                      plan: plan,
                      initialLocation: stub.initialLocation,
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-dialog')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('mux-perm-hint')), findsOneWidget);
    expect(find.textContaining('永久拒绝'), findsOneWidget);
    await tester.tap(find.byKey(const Key('mux-open-settings')));
    await tester.pumpAndSettle();
    expect(stub.settingsOpened, isTrue);
  });

  testWidgets('多选「保存到本地」按钮：未选禁用，已选打开预检并执行一次回调', (tester) async {
    final entries = [
      makeEntry(entryDir: p.join(temp.path, 'sel'), title: '多选'),
    ];
    final plan = MuxPreflightPlan(items: [_item(temp, '多选', key: 'sel')]);
    stub.plan = plan;
    stub.assessment = _okAssessment(150);
    final ctr = _FakeMultiSelect();
    var completed = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MuxSaveLocalButton(
            ctr: ctr,
            entriesBuilder: () => entries,
            onCompleted: () => completed++,
            service: stub,
          ),
        ),
      ),
    );
    expect(find.text('保存到本地'), findsOneWidget);
    TextButton button() =>
        tester.widget<TextButton>(find.byKey(const Key('mux-save-local-btn')));
    expect(button().onPressed, isNull);

    ctr.count.value = 1;
    await tester.pump();
    expect(button().onPressed, isNotNull);
    await tester.tap(find.byKey(const Key('mux-save-local-btn')));
    await tester.pumpAndSettle();
    expect(find.text('可合并 1 项'), findsOneWidget);

    await tester.tap(find.byKey(const Key('mux-confirm')));
    await tester.pumpAndSettle();
    expect(stub.enqueueCalls, 1);
    expect(completed, 1);
  });

  testWidgets('徽标状态：排队中/合并中 xx%/待保存/已保存/失败', (tester) async {
    MuxJob job(
      MuxJobStatus status, {
      double progress = 0,
      bool skipped = false,
    }) => MuxJob(
      id: 'j',
      batchId: 'b',
      entryKey: 'k',
      entryDir: '/e',
      typeTag: '80',
      title: 't',
      baseName: 't',
      kind: MuxJobKind.merge,
      videoPath: '/v',
      audioPath: '/a',
      videoSize: 1,
      videoMtimeMs: 1,
      audioSize: 1,
      audioMtimeMs: 1,
      containerStrategy: MuxContainerStrategy.auto,
      conflictPolicy: MuxConflictPolicy.rename,
      sourceFingerprint: 'f',
      auto: false,
      status: status,
      progress: progress,
      skipped: skipped,
      createdAt: 1,
      updatedAt: 1,
    );

    Future<void> pumpBadge(MuxJob j, String expected) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                const SizedBox(width: 160, height: 100),
                MuxEntryBadge(job: j),
              ],
            ),
          ),
        ),
      );
      expect(find.text(expected), findsOneWidget);
    }

    await pumpBadge(job(MuxJobStatus.queued), '排队中');
    await pumpBadge(job(MuxJobStatus.muxing, progress: 0.5), '合并中 50%');
    await pumpBadge(job(MuxJobStatus.needsPermission), '待保存');
    await pumpBadge(job(MuxJobStatus.done), '已保存');
    await pumpBadge(job(MuxJobStatus.failed), '失败');
    await pumpBadge(job(MuxJobStatus.done, skipped: true), '已跳过');
  });

  testWidgets('正在缓存页没有「保存到本地」入口', (tester) async {
    final downloadRoot = p.join(temp.path, 'downloads');
    Directory(downloadRoot).createSync(recursive: true);
    downloadPath = downloadRoot;
    final ds = _DownloadServiceStub();
    ds.initDownloadList();
    await ds.waitForInitialization;
    Get.put<DownloadService>(ds);

    final entry = makeEntry(
      entryDir: p.join(downloadRoot, '123', 'c_1'),
      title: '缓存中视频',
      isCompleted: false,
    );
    // 提供合法 1x1 PNG 封面，避免网络图片请求。
    File(p.join(entry.entryDirPath, 'cover.jpg'))
      ..createSync(recursive: true)
      ..writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
        ),
      );
    ds.waitDownloadQueue.add(entry);

    await tester.pumpWidget(GetMaterialApp(home: const DownloadingPage()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('正在缓存'), findsOneWidget);
    expect(find.text('保存到本地'), findsNothing);

    // 进入多选后仍没有保存到本地入口。
    await tester.tap(find.byIcon(Icons.edit_note));
    await tester.pump();
    expect(find.textContaining('已选:'), findsOneWidget);
    expect(find.text('保存到本地'), findsNothing);
    expect(find.text('移除'), findsOneWidget);
    Get.delete<DownloadService>(force: true);
  });

  testWidgets('底部任务条与任务面板：逐项状态、汇总与失败重试入口', (tester) async {
    final done = _makeJob(
      id: 'j-done',
      batchId: 'b1',
      status: MuxJobStatus.done,
      title: '成功项',
      container: 'mkv',
      failedContainers: const ['mp4'],
      fallbackUsed: true,
      savedName: '成功项.mkv',
    );
    final skipped = _makeJob(
      id: 'j-skip',
      batchId: 'b1',
      status: MuxJobStatus.done,
      title: '跳过项',
      skipped: true,
    );
    final failed = _makeJob(
      id: 'j-fail',
      batchId: 'b1',
      status: MuxJobStatus.failed,
      title: '失败项',
      errorCode: 'sourceChanged',
      errorMessage: '源分片已被修改，请重新合并',
    );
    stub.jobs.addAll([done, skipped, failed]);
    stub.batches.add(
      MuxBatchRecord(
        id: 'b1',
        createdAt: 1,
        jobIds: ['j-done', 'j-skip', 'j-fail'],
        skipped: const [
          MuxSkippedEntry(title: '仅视频轨', reason: '没有独立音轨，仅视频轨不冒充音画合并'),
        ],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: MuxTaskBar(service: stub)),
      ),
    );
    expect(find.byKey(const Key('mux-task-headline')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('mux-task-summary'))).data,
      '成功 1 / 跳过 2 / 失败 1 · 容器回退 1 项',
    );
    expect(find.text('保存失败 1 项'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('mux-task-fallback'))).data,
      '原选择的 MP4 容器合并失败，已自动改用 MKV 容器并保存为 .mkv',
    );

    await tester.tap(find.byKey(const Key('mux-task-view')));
    await tester.pumpAndSettle();
    expect(find.text('本地保存任务'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('mux-panel-summary'))).data,
      '成功 1 / 跳过 2 / 失败 1 · 容器回退 1 项',
    );
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey('mux-fallback-j-done')))
          .data,
      '原选择的 MP4 容器合并失败，已自动改用 MKV 容器并保存为 .mkv',
    );
    expect(find.byKey(const ValueKey('mux-retry-j-fail')), findsOneWidget);
    expect(find.textContaining('源分片已被修改'), findsOneWidget);
    expect(find.textContaining('没有独立音轨'), findsOneWidget);
  });

  test('单条菜单动作：可合并/重新保存/Type1/无音轨/纯音频/运行中', () async {
    final entry = makeEntry(entryDir: p.join(temp.path, 'menu'), title: '菜单视频');
    writeSource(entry);
    final info = muxMenuInfoForEntry(entry, service: stub);
    expect(info.kind, MuxMenuActionKind.merge);
    expect(info.enabled, isTrue);
    expect(info.label, '合并并保存到本地…');

    final key = inspectMuxEntrySync(entry).entryKey;
    final job = _makeJob(
      id: 'menu-job',
      batchId: 'mb',
      status: MuxJobStatus.done,
      title: '菜单视频',
      entryKey: key,
      entryDir: entry.entryDirPath,
      typeTag: entry.typeTag,
      videoPath: videoPathOf(entry),
      audioPath: audioPathOf(entry),
      videoSize: 100,
      audioSize: 50,
      sourceFingerprint: key,
      savedName: '菜单视频.mp4',
    );
    stub.jobs.add(job);
    final afterSaved = muxMenuInfoForEntry(entry, service: stub);
    expect(afterSaved.label, '重新保存到本地…');
    expect(afterSaved.enabled, isTrue);

    job.status = MuxJobStatus.muxing;
    job.progress = 0.4;
    final busy = muxMenuInfoForEntry(entry, service: stub);
    expect(busy.enabled, isFalse);
    expect(busy.label, contains('合并中 40%'));
    stub.jobs.clear();

    final type1 = makeEntry(
      entryDir: p.join(temp.path, 'menu-t1'),
      title: '单文件',
      mediaType: 1,
    );
    Directory(p.join(type1.entryDirPath, '80')).createSync(recursive: true);
    File(p.join(type1.entryDirPath, '80', '0.mp4')).writeAsBytesSync([1, 2]);
    final type1Info = muxMenuInfoForEntry(type1, service: stub);
    expect(type1Info.enabled, isFalse);
    expect(type1Info.label, contains('无需合并'));
    expect(type1Info.label, contains('已是单文件 MP4'));

    final noAudio = makeEntry(
      entryDir: p.join(temp.path, 'menu-na'),
      title: '仅视频',
      hasDashAudio: false,
    );
    writeSource(noAudio, createAudio: false);
    final noAudioInfo = muxMenuInfoForEntry(noAudio, service: stub);
    expect(noAudioInfo.enabled, isFalse);
    expect(noAudioInfo.label, contains('不冒充音画合并'));

    final audioOnly = makeEntry(
      entryDir: p.join(temp.path, 'menu-audio'),
      title: '纯音频',
      audioOnly: true,
    );
    writeSource(audioOnly, createAudio: false);
    final audioInfo = muxMenuInfoForEntry(audioOnly, service: stub);
    expect(audioInfo.kind, MuxMenuActionKind.audioExport);
    expect(audioInfo.enabled, isTrue);
    expect(audioInfo.label, '导出音频…');
  });

  test('容器回退提示文案：完成/失败/未回退/跳过', () {
    final done = _makeJob(
      id: 'f-done',
      batchId: 'fb',
      status: MuxJobStatus.done,
      container: 'mkv',
      failedContainers: const ['mp4'],
      fallbackUsed: true,
      savedName: '视频.mkv',
    );
    expect(muxFallbackNotice(done), '原选择的 MP4 容器合并失败，已自动改用 MKV 容器并保存为 .mkv');

    final failed = _makeJob(
      id: 'f-fail',
      batchId: 'fb',
      status: MuxJobStatus.failed,
      container: 'mkv',
      failedContainers: const ['mp4', 'mkv'],
      fallbackUsed: true,
    );
    expect(muxFallbackNotice(failed), '原选择的 MP4 容器合并失败，已自动改用 MKV 容器，但仍失败');

    final skipped = _makeJob(
      id: 'f-skip',
      batchId: 'fb',
      status: MuxJobStatus.done,
      container: 'mp4',
      failedContainers: const ['mkv'],
      fallbackUsed: true,
      skipped: true,
    );
    expect(
      muxFallbackNotice(skipped),
      '原选择的 MKV 容器合并失败，已自动改用 MP4 容器（同名文件已存在，已跳过）',
    );

    final normal = _makeJob(
      id: 'f-normal',
      batchId: 'fb',
      status: MuxJobStatus.done,
      container: 'mp4',
    );
    expect(normal.fallbackUsed, isFalse);
    expect(muxFallbackNotice(normal), isNull);
    final summary = summarizeMuxJobs([done, failed, skipped, normal]);
    expect(summary.fallbacks, 3);
    expect(muxTaskSummaryLine(summary), '成功 2 / 跳过 1 / 失败 1 · 容器回退 3 项');
  });
}

MuxJob _makeJob({
  required String id,
  required String batchId,
  required MuxJobStatus status,
  String title = '任务',
  String entryKey = 'k',
  String entryDir = '/e',
  String? typeTag = '80',
  String videoPath = '/v',
  String audioPath = '/a',
  int videoSize = 1,
  int audioSize = 1,
  String sourceFingerprint = 'f',
  String? savedName,
  bool skipped = false,
  String? errorCode,
  String? errorMessage,
  String? container,
  List<String> failedContainers = const [],
  bool fallbackUsed = false,
}) {
  final job = MuxJob(
    id: id,
    batchId: batchId,
    entryKey: entryKey,
    entryDir: entryDir,
    typeTag: typeTag,
    title: title,
    baseName: title,
    kind: MuxJobKind.merge,
    videoPath: videoPath,
    audioPath: audioPath,
    videoSize: videoSize,
    videoMtimeMs: 1,
    audioSize: audioSize,
    audioMtimeMs: 1,
    containerStrategy: MuxContainerStrategy.auto,
    conflictPolicy: MuxConflictPolicy.rename,
    sourceFingerprint: sourceFingerprint,
    auto: false,
    status: status,
    container: container,
    skipped: skipped,
    savedName: savedName,
    errorCode: errorCode,
    errorMessage: errorMessage,
    createdAt: 1,
    updatedAt: 1,
  );
  job.failedContainers.addAll(failedContainers);
  job.fallbackUsed = fallbackUsed;
  return job;
}

List<MuxEnqueueResult?> currentResults = [];
