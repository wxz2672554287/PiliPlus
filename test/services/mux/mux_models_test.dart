import 'dart:convert';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/mux/mux_container_planner.dart';
import 'package:PiliPlus/services/mux/mux_engine.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_naming.dart';
import 'package:flutter_test/flutter_test.dart';

MuxEntryFacts _facts({
  bool isCompleted = true,
  int mediaType = 2,
  bool audioOnly = false,
  bool hasDashAudio = true,
  bool videoExists = true,
  bool audioExists = true,
  int videoSize = 100,
  int audioSize = 50,
}) => MuxEntryFacts(
  isCompleted: isCompleted,
  mediaType: mediaType,
  audioOnly: audioOnly,
  hasDashAudio: hasDashAudio,
  videoExists: videoExists,
  audioExists: audioExists,
  videoSize: videoSize,
  audioSize: audioSize,
);

BiliDownloadEntryInfo _entry({
  String title = '标题',
  String? part,
  int avid = 0,
  int cid = 9,
}) {
  final entry = BiliDownloadEntryInfo(
    isCompleted: true,
    totalBytes: 0,
    downloadedBytes: 0,
    title: title,
    cover: '',
    preferedVideoQuality: 80,
    guessedTotalBytes: 0,
    totalTimeMilli: 0,
    danmakuCount: 0,
    avid: avid,
    bvid: 'BV1',
    pageData: PageInfo(
      cid: cid,
      page: 1,
      hasAlias: false,
      tid: 0,
      part: part,
    ),
  );
  return entry;
}

void main() {
  group('canMerge 矩阵', () {
    test('全部条件满足才可合并', () {
      expect(canMerge(_facts()), isTrue);
      expect(evaluateMuxEligibility(_facts()).canMerge, isTrue);
    });

    test('每个条件单独破坏都不可合并并给出原因', () {
      expect(canMerge(_facts(isCompleted: false)), isFalse);
      expect(
        evaluateMuxEligibility(_facts(isCompleted: false)).mergeBlock,
        MuxIneligibleReason.notCompleted,
      );
      expect(canMerge(_facts(audioOnly: true)), isFalse);
      expect(
        evaluateMuxEligibility(_facts(audioOnly: true)).mergeBlock,
        MuxIneligibleReason.audioOnly,
      );
      expect(canMerge(_facts(hasDashAudio: false)), isFalse);
      expect(
        evaluateMuxEligibility(_facts(hasDashAudio: false)).mergeBlock,
        MuxIneligibleReason.noDashAudio,
      );
      expect(canMerge(_facts(mediaType: 1)), isFalse);
      expect(
        evaluateMuxEligibility(_facts(mediaType: 1)).mergeBlock,
        MuxIneligibleReason.type1SingleFile,
      );
      expect(canMerge(_facts(mediaType: 3)), isFalse);
      expect(canMerge(_facts(videoExists: false)), isFalse);
      expect(
        evaluateMuxEligibility(_facts(videoExists: false)).mergeBlock,
        MuxIneligibleReason.videoMissing,
      );
      expect(canMerge(_facts(audioExists: false)), isFalse);
      expect(
        evaluateMuxEligibility(_facts(audioExists: false)).mergeBlock,
        MuxIneligibleReason.audioMissing,
      );
      expect(canMerge(_facts(videoSize: 0)), isFalse);
      expect(
        evaluateMuxEligibility(_facts(videoSize: 0)).mergeBlock,
        MuxIneligibleReason.videoEmpty,
      );
      expect(canMerge(_facts(audioSize: 0)), isFalse);
      expect(
        evaluateMuxEligibility(_facts(audioSize: 0)).mergeBlock,
        MuxIneligibleReason.audioEmpty,
      );
    });

    test('audioOnly 不可合并但可导出音频；缺文件时不可导出', () {
      final ok = evaluateMuxEligibility(
        _facts(audioOnly: true, audioExists: false, audioSize: 0),
      );
      expect(ok.canMerge, isFalse);
      expect(ok.canExportAudio, isTrue);
      final missing = evaluateMuxEligibility(
        _facts(audioOnly: true, videoExists: false, videoSize: 0),
      );
      expect(missing.canExportAudio, isFalse);
      expect(missing.audioBlock, MuxIneligibleReason.audioMissing);
      final empty = evaluateMuxEligibility(
        _facts(audioOnly: true, videoSize: 0),
      );
      expect(empty.audioBlock, MuxIneligibleReason.audioEmpty);
    });
  });

  group('文件名清洗', () {
    test('非法字符与多余空白', () {
      expect(
        MuxNaming.sanitize('a<b>c:d"e/f\\g|h?i*j\u0001k', fallback: 'f'),
        'a_b_c_d_e_f_g_h_i_j_k',
      );
      expect(MuxNaming.sanitize('  a   b  ', fallback: 'f'), 'a b');
    });

    test('Windows 保留名大小写与带扩展名', () {
      expect(MuxNaming.sanitize('CON', fallback: 'f'), '_CON');
      expect(MuxNaming.sanitize('con.txt', fallback: 'f'), '_con.txt');
      expect(MuxNaming.sanitize('nul', fallback: 'f'), '_nul');
      expect(MuxNaming.sanitize('com1', fallback: 'f'), '_com1');
      expect(MuxNaming.sanitize('LPT9', fallback: 'f'), '_LPT9');
      expect(MuxNaming.sanitize('console', fallback: 'f'), 'console');
    });

    test('尾部点与空格剥离', () {
      expect(MuxNaming.sanitize('标题...  ', fallback: 'f'), '标题');
      expect(MuxNaming.sanitize('...', fallback: 'avid_1'), 'avid_1');
      expect(MuxNaming.sanitize('  ', fallback: 'cid_2'), 'cid_2');
    });

    test('超长截断到 120 个码点并再次去尾部点', () {
      final long = '${'长' * 150}.';
      final result = MuxNaming.sanitize(long, fallback: 'f');
      expect(result.runes.length, MuxNaming.maxBaseLength);
      expect(result.endsWith('.'), isFalse);
    });

    test('空标题回落 title/avid/cid', () {
      expect(MuxNaming.buildBaseName(_entry(title: '   ')), 'cid_9');
      expect(
        MuxNaming.buildBaseName(_entry(title: ' ', avid: 12345)),
        'avid_12345',
      );
      expect(MuxNaming.buildBaseName(_entry(title: '标题', part: 'P1')), '标题 - P1');
      expect(MuxNaming.buildBaseName(_entry(title: '标题')), '标题');
    });

    test('重名自动追加 (2)/(3)', () {
      final existing = <String>{'名称.mp4', '名称 (2).mp4'};
      final name = MuxNaming.uniqueFileName(
        base: '名称',
        ext: 'mp4',
        exists: existing.contains,
      );
      expect(name, '名称 (3).mp4');
      final free = MuxNaming.uniqueFileName(
        base: '其他',
        ext: 'mp4',
        exists: existing.contains,
      );
      expect(free, '其他.mp4');
    });

    test('isSafeFileName 拒绝路径穿越', () {
      expect(MuxNaming.isSafeFileName('a.mp4'), isTrue);
      expect(MuxNaming.isSafeFileName('../a.mp4'), isFalse);
      expect(MuxNaming.isSafeFileName('a/b.mp4'), isFalse);
      expect(MuxNaming.isSafeFileName(''), isFalse);
    });
  });

  group('容器策略', () {
    const aac = MuxProbeResult(
      hasVideo: false,
      hasAudio: true,
      audioCodecs: ['aac'],
    );
    const flac = MuxProbeResult(
      hasVideo: false,
      hasAudio: true,
      audioCodecs: ['flac'],
    );
    const avc = MuxProbeResult(
      hasVideo: true,
      hasAudio: false,
      videoCodecs: ['avc1'],
    );

    test('自动：AAC+AVC 推荐 MP4，FLAC 推荐 MKV', () {
      expect(
        planMuxContainers(
          strategy: MuxContainerStrategy.auto,
          kind: MuxJobKind.merge,
          videoProbe: avc,
          audioProbe: aac,
        ),
        ['mp4', 'mkv'],
      );
      expect(
        planMuxContainers(
          strategy: MuxContainerStrategy.auto,
          kind: MuxJobKind.merge,
          videoProbe: avc,
          audioProbe: flac,
        ),
        ['mkv', 'mp4'],
      );
    });

    test('尽量 MP4/尽量 MKV 优先指定容器并保留回退', () {
      expect(
        planMuxContainers(
          strategy: MuxContainerStrategy.preferMp4,
          kind: MuxJobKind.merge,
          videoProbe: avc,
          audioProbe: flac,
        ),
        ['mp4', 'mkv'],
      );
      expect(
        planMuxContainers(
          strategy: MuxContainerStrategy.preferMkv,
          kind: MuxJobKind.merge,
          videoProbe: avc,
          audioProbe: aac,
        ),
        ['mkv', 'mp4'],
      );
    });

    test('纯音频：FLAC 输出 flac，其它输出 m4a', () {
      expect(
        planMuxContainers(
          strategy: MuxContainerStrategy.auto,
          kind: MuxJobKind.audioExport,
          videoProbe: const MuxProbeResult(
            hasVideo: false,
            hasAudio: true,
            audioCodecs: ['flac'],
          ),
        ),
        ['flac'],
      );
      expect(
        planMuxContainers(
          strategy: MuxContainerStrategy.auto,
          kind: MuxJobKind.audioExport,
          videoProbe: const MuxProbeResult(
            hasVideo: false,
            hasAudio: true,
            audioCodecs: ['aac'],
          ),
        ),
        ['m4a'],
      );
    });
  });

  group('空间预检与预检计划', () {
    test('峰值=成品+副本+64MiB，72 位整数安全', () {
      const output = 3 * 1024 * 1024 * 1024; // 3GiB
      final report = assessMuxSpace(
        outputBytes: output,
        stagingFreeBytes: heightFree,
        targetFreeBytes: heightFree,
        sameVolume: true,
      );
      expect(report.peakBytes, output * 2 + kMuxSafetyMarginBytes);
      expect(report.peakBytes, greaterThan(4 * 1024 * 1024 * 1024));
      expect(report.ok, isTrue);
      expect(report.stagingRequiredBytes, report.peakBytes);
    });

    test('同卷空间不足与异卷分别校验', () {
      const output = 1 * 1024 * 1024 * 1024;
      final peak = output * 2 + kMuxSafetyMarginBytes;
      final sameLow = assessMuxSpace(
        outputBytes: output,
        stagingFreeBytes: peak - 1,
        targetFreeBytes: heightFree,
        sameVolume: true,
      );
      expect(sameLow.ok, isFalse);
      expect(sameLow.message, contains('存储空间不足'));

      final separateStagingLow = assessMuxSpace(
        outputBytes: output,
        stagingFreeBytes: output,
        targetFreeBytes: heightFree,
        sameVolume: false,
      );
      expect(separateStagingLow.ok, isFalse);
      expect(separateStagingLow.message, contains('暂存空间不足'));

      final separateOk = assessMuxSpace(
        outputBytes: output,
        stagingFreeBytes: output + kMuxSafetyMarginBytes,
        targetFreeBytes: output + kMuxSafetyMarginBytes,
        sameVolume: false,
      );
      expect(separateOk.ok, isTrue);
    });

    test('预检计划统计与二次确认阈值', () {
      final items = <MuxPreflightItem>[
        for (var i = 0; i < kMuxLargeCount + 1; i++)
          MuxPreflightItem(
            entry: _entry(title: 't$i'),
            kind: MuxJobKind.merge,
            facts: _facts(),
            reason: null,
            entryKey: 'k$i',
            baseName: 't$i',
            videoPath: 'v$i',
            audioPath: 'a$i',
            sourceBytes: i == 0 ? 1024 : 0,
          ),
      ];
      final plan = MuxPreflightPlan(items: items);
      expect(plan.mergeCount, kMuxLargeCount + 1);
      expect(plan.skippedCount, 0);
      expect(plan.sourceBytes, 1024);
      expect(plan.peakBytes, 1024 * 2 + kMuxSafetyMarginBytes);
      expect(plan.needsLargeConfirm, isTrue);
    });
  });

  group('entry.json muxPending 兼容', () {
    test('旧记录缺省为 false；写入后往返保持', () {
      final entry = _entry(title: 'x');
      entry.entryDirPath = '/tmp/e';
      final json = entry.toJson();
      expect(json.containsKey('mux_pending'), isFalse);
      final old = BiliDownloadEntryInfo.fromJson(
        {...json, 'page_data': null, 'source': null, 'ep': null},
        '/tmp/e',
      );
      expect(old.muxPending, isFalse);

      entry.muxPending = true;
      final encoded = jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>;
      expect(encoded['mux_pending'], isTrue);
      final restored = BiliDownloadEntryInfo.fromJson(encoded, '/tmp/e');
      expect(restored.muxPending, isTrue);
    });
  });
}

const int heightFree = 100 * 1024 * 1024 * 1024;
