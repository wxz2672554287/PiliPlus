import 'dart:async';
import 'dart:math' as math;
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
    required this.pauses,
    required this.maxPauseMs,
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

  /// 连续帧间隔超过暂停阈值（≥33ms 且 ≥4 个刷新周期）的次数。
  /// 这些间隔通常是输入空隙/截图停顿，不计入 dropped 与 fps，单独报告。
  final int pauses;

  /// 最大暂停间隔（ms）；无暂停为 0。
  final double maxPauseMs;
  final double windowMs;

  /// 单行日志，便于从 logcat / 控制台抓取做 A/B 对比。
  String toLogLine() {
    String f(double v) => v.toStringAsFixed(2);
    return '[PERF_PROBE] frames=$frames target_fps=${refreshRate.toStringAsFixed(0)} '
        'window_ms=${windowMs.toStringAsFixed(0)} '
        'avg_fps=${avgFps.toStringAsFixed(1)} min_fps=${minFps.toStringAsFixed(1)} '
        'jank=$jankFrames dropped=$droppedFrames '
        'pauses=$pauses max_pause_ms=${f(maxPauseMs)} '
        'build_ms[p50=${f(buildP50Ms)} p95=${f(buildP95Ms)} p99=${f(buildP99Ms)} avg=${f(avgBuildMs)}] '
        'raster_ms[p50=${f(rasterP50Ms)} p95=${f(rasterP95Ms)} p99=${f(rasterP99Ms)} avg=${f(avgRasterMs)}] '
        'interval_ms[p50=${f(intervalP50Ms)} p95=${f(intervalP95Ms)} p99=${f(intervalP99Ms)}]';
  }
}

/// 帧耗时累加器：纯 Dart，可单测（不依赖 SchedulerBinding）。
///
/// - build/raster：所有帧的 Duration 分布（p50/p95/p99）。
/// - interval：相邻帧 vsyncStart 间隔（ms），超过 [idleGapMs] 视为页面空闲后
///   的首帧，不计入统计；落在 (暂停阈值, idleGapMs] 的间隔视为输入空隙/暂停，
///   单独计入 pauses，不计入 dropped 与 fps。
/// - 刷新率：Windows 的 `display.refreshRate` 可能只返回 60，而实际窗口在
///   180Hz 显示器上。默认开启 [autoDetectRefreshRate] 时，用有效帧间隔的众数
///   （0.25ms 分桶，忽略 <3ms 的异常值）估计实际刷新率，且仅在比配置值高
///   15% 以上时采用；也可通过构造参数/环境变量显式指定。
/// - jank：build + raster 超过按有效刷新率算出的单帧预算（1000/refreshRate ms）的帧。
/// - dropped：仅在活跃间隔内按 有效刷新周期 估算丢帧；暂停不在此列。
class FramePerfAccumulator {
  FramePerfAccumulator({
    double refreshRate = 60.0,
    this.autoDetectRefreshRate = true,
  }) : configuredRefreshRate = refreshRate > 0 ? refreshRate : 60.0;

  /// 调用方配置的刷新率（display / 环境变量 / 测试参数）。
  final double configuredRefreshRate;

  /// 是否允许根据观测到的帧间隔修正偏低的配置刷新率。
  final bool autoDetectRefreshRate;

  /// 最近一次 snapshot 采用的有效刷新率；默认等于 [configuredRefreshRate]。
  double refreshRate = 60.0;

  /// 超过该间隔（ms）的相邻帧视为空闲后的首帧，不参与任何统计。
  static const double idleGapMs = 500.0;

  final List<double> _buildMs = <double>[];
  final List<double> _rasterMs = <double>[];
  final List<double> _intervals = <double>[];
  int _frames = 0;
  int? _firstVsyncUs;
  int? _lastVsyncUs;
  int? _lastSeenVsyncUs;

  int get frameCount => _frames;
  bool get hasSamples => _frames > 0;

  /// 已记录的相邻帧间隔数（含暂停与活跃间隔，>idleGapMs 的空闲间隔除外）。
  int get intervalCount => _intervals.length;

  void addFrame(FrameTiming timing) {
    _frames++;
    final buildMs = timing.buildDuration.inMicroseconds / 1000.0;
    final rasterMs = timing.rasterDuration.inMicroseconds / 1000.0;
    _buildMs.add(buildMs);
    _rasterMs.add(rasterMs);
    final vsyncUs = timing.timestampInMicroseconds(FramePhase.vsyncStart);
    _firstVsyncUs ??= vsyncUs;
    _lastSeenVsyncUs = vsyncUs;
    final last = _lastVsyncUs;
    if (last != null) {
      final intervalMs = (vsyncUs - last) / 1000.0;
      if (intervalMs > 0 && intervalMs <= idleGapMs) {
        _intervals.add(intervalMs);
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
    final effectiveRate = _effectiveRefreshRate();
    refreshRate = effectiveRate;
    final periodMs = 1000.0 / effectiveRate;
    // 暂停阈值：至少 33ms 且至少 4 个刷新周期。180Hz 下为 33ms，
    // 60Hz 下为 66.7ms；正常连续渲染的 1-3 帧小抖动仍会进入活跃统计。
    final pauseThresholdMs = math.max(4.0 * periodMs, 33.0);
    final activeIntervals = <double>[];
    final pauses = <double>[];
    var dropped = 0;
    for (final interval in _intervals) {
      if (interval > pauseThresholdMs) {
        pauses.add(interval);
        continue;
      }
      activeIntervals.add(interval);
      final droppedThis = (interval / periodMs).round() - 1;
      if (droppedThis > 0) dropped += droppedThis;
    }
    var jank = 0;
    for (var i = 0; i < _frames; i++) {
      if (_buildMs[i] + _rasterMs[i] > periodMs) jank++;
    }
    final build = _stats(_buildMs);
    final raster = _stats(_rasterMs);
    final interval = _stats(activeIntervals);
    final windowMs = (_firstVsyncUs != null && _lastSeenVsyncUs != null)
        ? (_lastSeenVsyncUs! - _firstVsyncUs!) / 1000.0
        : 0.0;
    final snapshot = FramePerfSnapshot(
      frames: _frames,
      refreshRate: effectiveRate,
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
      jankFrames: jank,
      droppedFrames: dropped,
      pauses: pauses.length,
      maxPauseMs: pauses.isEmpty ? 0.0 : pauses.reduce(math.max),
      windowMs: windowMs < 0 ? 0 : windowMs,
    );
    if (reset) _clear();
    return snapshot;
  }

  /// 根据有效帧间隔众数估计真实 vsync 周期，修正偏低（典型是恒为 60）的
  /// 配置刷新率。样本不足 8 个或众数不在 [30,360]Hz 时保持配置值。
  double _effectiveRefreshRate() {
    final configured = configuredRefreshRate;
    if (!autoDetectRefreshRate || _intervals.length < 8) return configured;
    final buckets = <int, int>{};
    final bucketSums = <int, double>{};
    for (final ms in _intervals) {
      // 忽略 <3ms（超过 360Hz 的异常/同 vsync 多帧时间戳）与 >100ms 的间隔
      if (ms < 3.0 || ms > 100.0) continue;
      final key = (ms * 4).round(); // 0.25ms 分桶
      buckets[key] = (buckets[key] ?? 0) + 1;
      bucketSums[key] = (bucketSums[key] ?? 0) + ms;
    }
    if (buckets.isEmpty) return configured;
    var bestKey = -1;
    var bestCount = 0;
    for (final entry in buckets.entries) {
      if (entry.value > bestCount) {
        bestCount = entry.value;
        bestKey = entry.key;
      }
    }
    if (bestKey < 0) return configured;
    // 用获胜桶内的实际间隔均值，避免 0.25ms 分桶量化误差。
    final meanMs = bucketSums[bestKey]! / bestCount;
    final observed = 1000.0 / meanMs;
    if (observed < 30.0 || observed > 360.0) return configured;
    return observed > configured * 1.15 ? observed : configured;
  }

  void _clear() {
    _buildMs.clear();
    _rasterMs.clear();
    _intervals.clear();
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
/// 可另设 `PILIPLUS_PERF_PROBE_TARGET_FPS=180` 显式指定目标刷新率（关闭自动探测）。
///
/// 日志字段口径见 [FramePerfAccumulator]：
/// - target_fps 是采用的有效刷新率（可能由帧间隔众数修正）；
/// - jank/dropped 都按该刷新率计算，不再用错误的 60Hz 预算；
/// - pauses/max_pause_ms 单独记录输入空隙（>33ms 且 >4 个刷新周期），
///   不混入 dropped/avg_fps；但主动画被暂停时也应结合这两个字段看。
/// - 原生滚轮是按需渲染（无动画时两帧间隔就是两次输入间隔），不能仅凭
///   interval 判断能力上限；应看连续动画/持续输入下的分布，或配合 PresentMon。
class FramePerfProbe {
  FramePerfProbe._();

  static final bool enabled = _computeEnabled();

  static const String probeEnv = 'PILIPLUS_PERF_PROBE';
  static const String probeFileEnv = 'PILIPLUS_PERF_PROBE_FILE';

  /// 可选：显式指定目标刷新率（Hz，如 180），关闭自动探测。
  static const String targetFpsEnv = 'PILIPLUS_PERF_PROBE_TARGET_FPS';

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
    double? envRate;
    final envText = readRuntimeEnv(targetFpsEnv)?.trim();
    if (envText != null && envText.isNotEmpty) {
      final parsed = double.tryParse(envText);
      if (parsed != null && parsed > 0) envRate = parsed;
    }
    final explicitRate = refreshRate ?? envRate;
    final reported =
        binding.platformDispatcher.implicitView?.display.refreshRate ?? 60.0;
    final rate = explicitRate ?? reported;
    _accumulator = FramePerfAccumulator(
      refreshRate: rate > 0 ? rate : 60.0,
      // Windows 上 display.refreshRate 可能恒为 60，而实际窗口在 180Hz 屏；
      // 自动模式用观测到的帧间隔众数修正。显式指定（参数/环境变量）优先。
      autoDetectRefreshRate: explicitRate == null,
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
