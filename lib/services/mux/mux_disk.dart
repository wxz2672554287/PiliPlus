import 'dart:ffi';
import 'dart:io';

import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:win32/win32.dart';

/// 卷可用空间探测抽象（测试可注入 Fake）。
abstract class DiskSpaceProbe {
  /// 返回 [path] 所在卷对当前用户可用的字节数；未知返回 -1。
  Future<int> freeBytes(String path);
}

/// 系统实现：Windows 走 GetDiskFreeSpaceEx，Android/iOS 走原生 MethodChannel，
/// Linux/macOS 走 df。
class PlatformDiskSpaceProbe implements DiskSpaceProbe {
  static const MethodChannel channel = MethodChannel('piliplus/mux_save');

  const PlatformDiskSpaceProbe();

  @override
  Future<int> freeBytes(String path) async {
    try {
      if (Platform.isWindows) {
        return _windowsFreeBytes(path);
      }
      if (Platform.isAndroid || Platform.isIOS) {
        final value = await channel.invokeMethod<int>('getFreeSpace', {
          'path': path,
        });
        return value ?? -1;
      }
      final result = await Process.run('df', ['-k', path]);
      if (result.exitCode != 0) return -1;
      final lines = (result.stdout as String).trim().split(RegExp(r'\r?\n'));
      if (lines.length < 2) return -1;
      final parts = lines.last.trim().split(RegExp(r'\s+'));
      if (parts.length < 4) return -1;
      final kb = int.tryParse(parts[3]);
      return kb == null ? -1 : kb * 1024;
    } catch (_) {
      return -1;
    }
  }

  int _windowsFreeBytes(String path) {
    final free = calloc<Uint64>();
    final total = calloc<Uint64>();
    final dir = Directory(path);
    final target = dir.existsSync() ? path : p.dirname(path);
    final native = target.toNativeUtf16();
    try {
      final result = GetDiskFreeSpaceEx(
        PCWSTR(native),
        free,
        total,
        nullptr,
      );
      if (!result.value) return -1;
      return free.value.toInt();
    } finally {
      calloc.free(native);
      calloc.free(free);
      calloc.free(total);
    }
  }
}

/// 判断两个路径是否大概率位于同一卷。仅用于空间预检的保守估算：
/// Windows 比较盘符/UNC 共享前缀，POSIX 默认视为同卷（均为 / 根）。
bool muxPathsLikelySameVolume(String pathA, String pathB) {
  if (!Platform.isWindows) return true;
  String key(String path) {
    final normalized = p.normalize(path).toLowerCase();
    if (normalized.startsWith('\\\\')) {
      final parts = normalized.substring(2).split('\\');
      if (parts.length >= 2) return '\\\\${parts[0]}\\${parts[1]}';
      return normalized;
    }
    return normalized.length >= 2 ? normalized.substring(0, 2) : normalized;
  }

  return key(pathA) == key(pathB);
}

/// 测试/预检可直接使用的挂载空间信息。
class StaticDiskSpaceProbe implements DiskSpaceProbe {
  final Map<String, int> freeByPrefix;
  final int? fallback;

  const StaticDiskSpaceProbe({this.freeByPrefix = const {}, this.fallback});

  @override
  Future<int> freeBytes(String path) async {
    String? matched;
    int? value;
    for (final entry in freeByPrefix.entries) {
      if (path.toLowerCase().startsWith(entry.key.toLowerCase()) &&
          (matched == null || entry.key.length > matched.length)) {
        matched = entry.key;
        value = entry.value;
      }
    }
    return value ?? fallback ?? -1;
  }
}

/// 将预检结果格式化成便于展示的字符串。
String describeMuxSpaceReport(MuxSpaceReport report) {
  String fmt(int? bytes) {
    if (bytes == null || bytes < 0) return '未知';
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

  final buffer = StringBuffer()
    ..write('峰值 ')
    ..write(fmt(report.peakBytes))
    ..write('（暂存 ')
    ..write(fmt(report.estimatedOutputBytes))
    ..write(' + 副本 + 64MiB）· 暂存可用 ')
    ..write(fmt(report.stagingFreeBytes))
    ..write(' · 目标可用 ')
    ..write(fmt(report.targetFreeBytes));
  return buffer.toString();
}
