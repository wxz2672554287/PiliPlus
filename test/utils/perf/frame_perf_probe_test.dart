import 'dart:ui' show FrameTiming;

import 'package:PiliPlus/utils/perf/frame_perf_probe.dart';
import 'package:flutter_test/flutter_test.dart';

FrameTiming _timing({
  required int vsyncUs,
  required int buildUs,
  required int rasterUs,
}) {
  return FrameTiming(
    vsyncStart: vsyncUs,
    buildStart: vsyncUs + 100,
    buildFinish: vsyncUs + 100 + buildUs,
    rasterStart: vsyncUs + 100 + buildUs + 50,
    rasterFinish: vsyncUs + 100 + buildUs + 50 + rasterUs,
    rasterFinishWallTime: vsyncUs + 100 + buildUs + 50 + rasterUs,
  );
}

void main() {
  group('FramePerfAccumulator', () {
    test('180Hz 稳定帧：平均/最低 fps 与 p50/p95/p99 正确', () {
      final acc = FramePerfAccumulator(refreshRate: 180);
      const intervalUs = 5556; // 180Hz
      const frameCount = 100;
      for (var i = 0; i < frameCount; i++) {
        acc.addFrame(
          _timing(
            vsyncUs: i * intervalUs,
            buildUs: 2000,
            rasterUs: 1000,
          ),
        );
      }
      final snap = acc.snapshot()!;
      expect(snap.frames, frameCount);
      expect(snap.avgFps, closeTo(180 / 1.00008, 0.5));
      expect(snap.minFps, closeTo(1000 / 5.556, 0.5));
      expect(snap.buildP50Ms, closeTo(2.0, 0.001));
      expect(snap.buildP95Ms, closeTo(2.0, 0.001));
      expect(snap.buildP99Ms, closeTo(2.0, 0.001));
      expect(snap.rasterP50Ms, closeTo(1.0, 0.001));
      expect(snap.intervalP50Ms, closeTo(5.556, 0.001));
      expect(snap.jankFrames, 0);
      expect(snap.droppedFrames, 0);
      expect(snap.toLogLine(), contains('[PERF_PROBE]'));
    });

    test('jank 帧与丢帧统计', () {
      final acc = FramePerfAccumulator(refreshRate: 180);
      // 帧 0：正常
      acc.addFrame(_timing(vsyncUs: 0, buildUs: 2000, rasterUs: 1000));
      // 帧 1：正常间隔，但 build+raster 超过 5.556ms 预算 → jank
      acc.addFrame(_timing(vsyncUs: 5556, buildUs: 4000, rasterUs: 2000));
      // 帧 2：间隔 11112us（2 帧预算）→ 丢 1 帧，且 jank
      acc.addFrame(_timing(vsyncUs: 16668, buildUs: 6000, rasterUs: 1000));
      final snap = acc.snapshot()!;
      expect(snap.jankFrames, 2);
      expect(snap.droppedFrames, 1);
      expect(snap.frames, 3);
      expect(snap.intervalP50Ms, closeTo((11112 + 5556) / 2 / 1000, 0.01));
    });

    test('空闲 gap 不计入 fps 与丢帧', () {
      final acc = FramePerfAccumulator(refreshRate: 60);
      acc
        ..addFrame(_timing(vsyncUs: 0, buildUs: 2000, rasterUs: 1000))
        ..addFrame(_timing(vsyncUs: 16667, buildUs: 2000, rasterUs: 1000));
      // 空闲 10 秒后的首帧
      acc
        ..addFrame(_timing(vsyncUs: 10000000000, buildUs: 2000, rasterUs: 1000))
        ..addFrame(_timing(vsyncUs: 10000016667, buildUs: 2000, rasterUs: 1000));
      final snap = acc.snapshot()!;
      expect(snap.frames, 4);
      expect(acc.intervalCount, 2);
      expect(snap.minFps, closeTo(60, 0.2));
      expect(snap.droppedFrames, 0);
    });

    test('百分位线性插值', () {
      final sorted = [1.0, 2.0, 3.0, 4.0, 5.0];
      expect(FramePerfAccumulator.percentile(sorted, 0.5), 3.0);
      expect(FramePerfAccumulator.percentile(sorted, 0.95), closeTo(4.8, 1e-9));
      expect(FramePerfAccumulator.percentile(sorted, 0.99), closeTo(4.96, 1e-9));
      expect(FramePerfAccumulator.percentile([7.0], 0.5), 7.0);
      expect(FramePerfAccumulator.percentile(const [], 0.5), 0.0);
    });

    test('snapshot(reset: true) 清空窗口', () {
      final acc = FramePerfAccumulator(refreshRate: 60);
      acc
        ..addFrame(_timing(vsyncUs: 0, buildUs: 1000, rasterUs: 1000))
        ..addFrame(_timing(vsyncUs: 16667, buildUs: 1000, rasterUs: 1000));
      final first = acc.snapshot(reset: true)!;
      expect(first.frames, 2);
      expect(acc.hasSamples, isFalse);
      expect(acc.snapshot(), isNull);
      acc.addFrame(_timing(vsyncUs: 33334, buildUs: 3000, rasterUs: 1000));
      final second = acc.snapshot()!;
      expect(second.frames, 1);
      expect(second.avgFps, 0);
      expect(second.buildP50Ms, closeTo(3.0, 0.001));
    });
  });

  test('默认未开启 PERF_PROBE 时 start 为空操作', () {
    expect(FramePerfProbe.enabled, isFalse);
    FramePerfProbe.start();
    expect(FramePerfProbe.isRunning, isFalse);
    expect(FramePerfProbe.accumulator, isNull);
  });
}
