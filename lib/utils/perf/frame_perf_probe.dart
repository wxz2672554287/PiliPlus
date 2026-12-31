import 'dart:async';
import 'dart:ui' show FramePhase, FrameTiming;

import 'package:PiliPlus/utils/perf/runtime_env.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// 帧耗时统计快照（单窗口）。
@immutable
class FramePerfSnapshot {
  const FramePerfSnapshot({
    required this.frames,
    required this.refreshRate,
    required this.avgFps,
    required this.minFps,
    required this.avgBuildMs,
    required this.avgRasterMs,
    required this.buildP50Ms,
    required this.buildP95Ms,
    required this.buildP99Ms,
    required this.rasterP50Ms,
    required this.rasterP95Ms,
    required this.rasterP99Ms,
    required this.intervalP50Ms,
    required this.intervalP95Ms,
    required this.intervalP99Ms,
    required this.jankFrames,
    required this.droppedFrames,
    required this.windowMs,
  });

  final int frames;
  final double refreshRate;
  final double avgFps;
  final double minFps;
  final double avgBuildMs;
  final double avgRasterMs;
  final double buildP50Ms;
  final double buildP95Ms;
  final double buildP99Ms;
  final double rasterP50Ms;
  final double rasterP95Ms;
  final double rasterP99Ms;
  final double intervalP50Ms;
  final double intervalP95Ms;
  final double intervalP99Ms;
  final int jankFrames;
  final int droppedFrames;
  final double windowMs;

  /// 单行日志，便于从 logcat / 控制台抓取做 A/B 对比。
  String toLogLine() {
    String f(double v) => v.toStringAsFixed(2);
    return '[PERF_PROBE] frames=$frames target_fps=${refreshRate.toStringAsFixed(0)} '
        'window_ms=${windowMs.toStringAsFixed(0)} '
        'avg_fps=${avgFps.toStringAsFixed(1)} min_fps=${minFps.toStringAsFixed(1)} '
        'jank=$jankFrames dropped=$droppedFrames '
        'build_ms[p50=${f(buildP50Ms)} p95=${f(buildP95Ms)} p99=${f(buildP99Ms)} avg=${f(avgBuildMs)}] '
        'raster_ms[p50=${f(rasterP50Ms)} p95=${f(rasterP95Ms)} p99=${f(rasterP99Ms)} avg=${f(avgRasterMs)}] '
        'interval_ms[p50=${f(intervalP50Ms)} p95=${f(intervalP95Ms)} p99=${f(intervalP99Ms)}]';
  }
}

/// 帧耗时累加器：纯 Dart，可单测（不依赖 SchedulerBinding）。
///
/// - build/raster：所有帧的 Duration 分布（p50/p95/p99）。
/// - interval：相邻帧 vsyncStart 间隔（ms），间隔超过 [idleGapMs] 视为页面
///   空闲后的首帧，不计入 fps/丢帧，避免空闲间隙污染均值。
/// - jank：build + raster 超过单帧预算（1000 / refreshRate ms）的帧。
/// - dropped：按 interval / 单帧预算估算的丢帧数。
class FramePerfAccumulator {
  FramePerfAccumulator({this.refreshRate = 60.0});

  double refreshRate;

  /// 空闲间隔阈值：两帧 vsyncStart 相差超过该值视为空闲恢复，不计入 fps。
  static const double idleGapMs = 500.0;

  final List<double> _buildMs = <double>[];
  final List<double> _rasterMs = <double>[];
  final List<double> _intervalMs = <double>[];
  int _jankFrames = 0;
  int _droppedFrames = 0;
  int _frames = 0;
  int? _lastVsyncUs;
  int? _firstVsyncUs;
  int? _lastSeenVsyncUs;

  int get frameCount => _frames;
  bool get hasSamples => _frames > 0;
  int get jankFrames => _jankFrames;
  int get droppedFrames => _droppedFrames;
  int get intervalCount => _intervalMs.length;

  double get _frameBudgetMs => 1000.0 / refreshRate;

  void addFrame(FrameTiming timing) {
    _frames++;
    final buildMs = timing.buildDuration.inMicroseconds / 1000.0;
    final rasterMs = timing.rasterDuration.inMicroseconds / 1000.0;
    _buildMs.add(buildMs);
    _rasterMs.add(rasterMs);
    if (buildMs + rasterMs > _frameBudgetMs) {
      _jankFrames++;
    }
    final vsyncUs = timing.timestampInMicroseconds(FramePhase.vsyncStart);
    _firstVsyncUs ??= vsyncUs;
    _lastSeenVsyncUs = vsyncUs;
    final last = _lastVsyncUs;
    if (last != null) {
      final intervalMs = (vsyncUs - last) / 1000.0;
      if (intervalMs > 0 && intervalMs <= idleGapMs) {
        _intervalMs.add(intervalMs);
        final dropped = (intervalMs / _frameBudgetMs).round() - 1;
        if (dropped > 0) _droppedFrames += dropped;
      }
    }
    _lastVsyncUs = vsyncUs;
  }

  /// 取当前窗口统计；[reset] 为 true 时同时清空累加器开始新窗口。
  FramePerfSnapshot? snapshot({bool reset = false}) {
    if (_frames == 0) {
      if (reset) _clear();
      return null;
    }
    final build = _stats(_buildMs);
    final raster = _stats(_rasterMs);
    final interval = _stats(_intervalMs);
    final windowMs = (_firstVsyncUs != null && _lastSeenVsyncUs != null)
        ? (_lastSeenVsyncUs! - _firstVsyncUs!) / 1000.0
        : 0.0;
    final snapshot = FramePerfSnapshot(
      frames: _frames,
      refreshRate: refreshRate,
      avgFps: interval.count == 0
          ? 0.0
          : interval.count * 1000.0 / interval.sum,
      minFps: interval.count == 0 || interval.max == 0
          ? 0.0
          : 1000.0 / interval.max,
      avgBuildMs: build.avg,
      avgRasterMs: raster.avg,
      buildP50Ms: build.p50,
      buildP95Ms: build.p95,
      buildP99Ms: build.p99,
      rasterP50Ms: raster.p50,
      rasterP95Ms: raster.p95,
      rasterP99Ms: raster.p99,
      intervalP50Ms: interval.p50,
      intervalP95Ms: interval.p95,
      intervalP99Ms: interval.p99,
      jankFrames: _jankFrames,
      droppedFrames: _droppedFrames,
      windowMs: windowMs < 0 ? 0 : windowMs,
    );
    if (reset) _clear();
    return snapshot;
  }

  void _clear() {
    _buildMs.clear();
    _rasterMs.clear();
    _intervalMs.clear();
    _jankFrames = 0;
    _droppedFrames = 0;
    _frames = 0;
    _lastVsyncUs = null;
    _firstVsyncUs = null;
    _lastSeenVsyncUs = null;
  }

  static _DistStats _stats(List<double> values) {
    if (values.isEmpty) {
      return const _DistStats(
        count: 0,
        sum: 0,
        avg: 0,
        max: 0,
        p50: 0,
        p95: 0,
        p99: 0,
      );
    }
    final sorted = List<double>.of(values)..sort();
    var sum = 0.0;
    for (final v in sorted) {
      sum += v;
    }
    return _DistStats(
      count: sorted.length,
      sum: sum,
      avg: sum / sorted.length,
      max: sorted.last,
      p50: percentile(sorted, 0.50),
      p95: percentile(sorted, 0.95),
      p99: percentile(sorted, 0.99),
    );
  }

  /// 线性插值百分位（[sorted] 必须升序，[p] ∈ [0, 1]）。
  static double percentile(List<double> sorted, double p) {
    if (sorted.isEmpty) return 0;
    if (sorted.length == 1) return sorted.first;
    final pos = (sorted.length - 1) * p;
    final lo = pos.floor();
    final hi = pos.ceil();
    if (lo == hi) return sorted[lo];
    final frac = pos - lo;
    return sorted[lo] + (sorted[hi] - sorted[lo]) * frac;
  }
}

class _DistStats {
  const _DistStats({
    required this.count,
    required this.sum,
    required this.avg,
    required this.max,
    required this.p50,
    required this.p95,
    required this.p99,
  });

  final int count;
  final double sum;
  final double avg;
  final double max;
  final double p50;
  final double p95;
  final double p99;
}

/// 滚动/帧率探针。
///
/// 启用方式（任一）：
/// - 编译期 `--dart-define=PERF_PROBE=true`（保留旧行为）；
/// - 运行期进程环境变量 `PILIPLUS_PERF_PROBE=1|true|on|yes`，
///   无需重新构建安装包即可在真实 release 窗口采集。
///
/// 通过 [SchedulerBinding.addTimingsCallback] 读取引擎真实帧耗时，
/// 每 [flushFrames] 帧或每 [flushInterval] 输出一行 [PERF_PROBE] 日志。
/// 默认（未设置环境变量且未 dart-define）时 [enabled] 为 false，不注册回调、
/// 不启动定时器；仅在首次访问时读一次环境变量。
///
/// 可另设 `PILIPLUS_PERF_PROBE_FILE=D:\\perf.log`，每行日志会追加写入该文件，
/// 便于从资源管理器启动的 release 窗口（无控制台）收集数据。
class FramePerfProbe {
  FramePerfProbe._();

  static final bool enabled = _computeEnabled();

  static const String probeEnv = 'PILIPLUS_PERF_PROBE';
  static const String probeFileEnv = 'PILIPLUS_PERF_PROBE_FILE';

  static bool _computeEnabled() {
    if (const bool.fromEnvironment('PERF_PROBE')) return true;
    return _parseFlag(readRuntimeEnv(probeEnv));
  }

  static bool _parseFlag(String? value) {
    if (value == null) return false;
    switch (value.trim().toLowerCase()) {
      case '1':
      case 'true':
      case 'on':
      case 'yes':
        return true;
      default:
        return false;
    }
  }

  static FramePerfAccumulator? _accumulator;
  static Timer? _timer;
  static bool _started = false;
  static int _flushFrames = 300;
  static Duration _flushInterval = const Duration(seconds: 5);

  static bool get isRunning => _started;
  static FramePerfAccumulator? get accumulator => _accumulator;

  static void start({
    double? refreshRate,
    int flushFrames = 300,
    Duration flushInterval = const Duration(seconds: 5),
  }) {
    if (!enabled || _started) return;
    _started = true;
    _flushFrames = flushFrames;
    _flushInterval = flushInterval;
    final binding = SchedulerBinding.instance;
    final rate =
        refreshRate ??
        binding.platformDispatcher.implicitView?.display.refreshRate ??
        60.0;
    _accumulator = FramePerfAccumulator(
      refreshRate: rate > 0 ? rate : 60.0,
    );
    binding.addTimingsCallback(_handleTimings);
    _timer = Timer.periodic(_flushInterval, (_) => _flush());
  }

  static void _handleTimings(List<FrameTiming> timings) {
    final accumulator = _accumulator;
    if (accumulator == null) return;
    for (final timing in timings) {
      accumulator.addFrame(timing);
    }
    if (accumulator.frameCount >= _flushFrames) {
      _flush();
    }
  }

  static void _flush() {
    final accumulator = _accumulator;
    if (accumulator == null) return;
    final snapshot = accumulator.snapshot(reset: true);
    if (snapshot == null) return;
    _emit(snapshot.toLogLine());
  }

  static void _emit(String line) {
    debugPrint(line);
    final path = readRuntimeEnv(probeFileEnv);
    if (path != null && path.trim().isNotEmpty) {
      appendRuntimeLog(path.trim(), line);
    }
  }

  /// 立即输出当前窗口并清空（测试/手动打点用）。
  static FramePerfSnapshot? flush() {
    final accumulator = _accumulator;
    if (accumulator == null) return null;
    final snapshot = accumulator.snapshot(reset: true);
    if (snapshot != null) _emit(snapshot.toLogLine());
    return snapshot;
  }

  static void stop() {
    if (!_started) return;
    _started = false;
    _timer?.cancel();
    _timer = null;
    SchedulerBinding.instance.removeTimingsCallback(_handleTimings);
    _accumulator = null;
  }
}
