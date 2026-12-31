import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/services/mux/mux_disk.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_naming.dart';
import 'package:path/path.dart' as p;

/// 保存位置权限/可用状态。
enum MuxPermissionState {
  granted,
  denied,
  permanentlyDenied,
  revoked,
  unavailable;

  bool get isGranted => this == MuxPermissionState.granted;
}

/// 保存目标位置（默认下载目录 / 用户选择的目录 / Android SAF 树 / iOS 书签）。
class MuxSaveLocation {
  final String id;
  final String kind;
  final String description;
  final String? path;
  final bool userPicked;

  const MuxSaveLocation({
    required this.id,
    required this.kind,
    required this.description,
    this.path,
    this.userPicked = false,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind,
    'description': description,
    'path': path,
    'userPicked': userPicked,
  };

  factory MuxSaveLocation.fromJson(Map<String, dynamic> json) =>
      MuxSaveLocation(
        id: json['id'] as String? ?? '',
        kind: json['kind'] as String? ?? '',
        description: json['description'] as String? ?? '',
        path: json['path'] as String?,
        userPicked: json['userPicked'] as bool? ?? false,
      );

  @override
  bool operator ==(Object other) =>
      other is MuxSaveLocation &&
      other.id == id &&
      other.kind == kind &&
      other.path == path;

  @override
  int get hashCode => Object.hash(id, kind, path);
}

/// 目录选择结果：取消时 canceled=true，不算失败。
class MuxPickResult {
  final MuxSaveLocation? location;
  final bool canceled;

  const MuxPickResult({this.location, this.canceled = false});

  const MuxPickResult.cancel() : location = null, canceled = true;
}

/// 目标位置探测结果（可用性 + 可用空间）。
class MuxLocationProbe {
  final bool available;
  final int? freeBytes;
  final String? code;
  final String? message;

  const MuxLocationProbe({
    required this.available,
    this.freeBytes,
    this.code,
    this.message,
  });
}

enum MuxPublishStatus { saved, skipped, needsPermission, failed, canceled }

/// 发布结果。
class MuxPublishOutcome {
  final MuxPublishStatus status;
  final String? savedName;
  final String? savedPath;
  final String? errorCode;
  final String? errorMessage;
  final bool permanentlyDenied;

  const MuxPublishOutcome({
    required this.status,
    this.savedName,
    this.savedPath,
    this.errorCode,
    this.errorMessage,
    this.permanentlyDenied = false,
  });

  const MuxPublishOutcome.saved({this.savedName, this.savedPath})
    : status = MuxPublishStatus.saved,
      errorCode = null,
      errorMessage = null,
      permanentlyDenied = false;

  const MuxPublishOutcome.skipped({this.savedName})
    : status = MuxPublishStatus.skipped,
      savedPath = null,
      errorCode = null,
      errorMessage = null,
      permanentlyDenied = false;

  const MuxPublishOutcome.canceled()
    : status = MuxPublishStatus.canceled,
      savedName = null,
      savedPath = null,
      errorCode = null,
      errorMessage = null,
      permanentlyDenied = false;

  const MuxPublishOutcome.failed({this.errorCode, this.errorMessage})
    : status = MuxPublishStatus.failed,
      savedName = null,
      savedPath = null,
      permanentlyDenied = false;

  const MuxPublishOutcome.needsPermission({
    this.errorCode,
    this.errorMessage,
    this.permanentlyDenied = false,
  }) : status = MuxPublishStatus.needsPermission,
       savedName = null,
       savedPath = null;
}

/// 发布请求。
class MuxPublishRequest {
  final String jobId;
  final String stagingPath;
  final String baseName;
  final String container;
  final MuxConflictPolicy conflictPolicy;
  final MuxSaveLocation location;
  final void Function(int written, int total)? onProgress;
  final bool Function()? isCancelled;

  const MuxPublishRequest({
    required this.jobId,
    required this.stagingPath,
    required this.baseName,
    required this.container,
    required this.conflictPolicy,
    required this.location,
    this.onProgress,
    this.isCancelled,
  });

  String get extension =>
      container.startsWith('.') ? container.substring(1) : container;

  String get displayName => '$baseName.$extension';

  String get mimeType => switch (extension.toLowerCase()) {
    'mp4' => 'video/mp4',
    'mkv' => 'video/x-matroska',
    'm4a' => 'audio/mp4',
    'flac' => 'audio/flac',
    _ => 'application/octet-stream',
  };
}

/// 三端保存适配抽象：Windows/桌面用 DartDirectorySaver，Android/iOS 用原生桥。
abstract class MuxSaver {
  String get platformName;

  bool get supportsDirectoryPicking => true;

  /// 默认保存位置（Windows Downloads/PiliPlus，Android MediaStore Download/PiliPlus，
  /// iOS Documents/PiliPlus）。
  Future<MuxSaveLocation> defaultLocation();

  /// 选择其他保存位置。返回 canceled 时调用方保持原位置，不算失败。
  Future<MuxPickResult> pickLocation({String? initialDirectory});

  /// 探测目标位置是否可用及可用空间（字节，未知为 -1/null）。
  Future<MuxLocationProbe> probeLocation(MuxSaveLocation location);

  Future<int> freeBytes(MuxSaveLocation location);

  Future<MuxPermissionState> permissionState(MuxSaveLocation location);

  /// 申请权限（Android<=28 WRITE_EXTERNAL_STORAGE；其他平台无系统弹窗）。
  Future<MuxPermissionState> requestPermission(MuxSaveLocation location);

  Future<bool> openSettings();

  Future<MuxPublishOutcome> publish(MuxPublishRequest request);
}

/// 桌面/通用目录保存：默认目录 + 目录选择 + .part 写入后原子 rename。
/// Windows 直接使用；也可用于测试及 Linux/macOS 桌面。
class DartDirectorySaver implements MuxSaver {
  @override
  final String platformName;

  final Future<String> Function() defaultDirectoryPath;
  final String defaultDescription;
  final Future<String?> Function()? pickDirectoryPath;
  final DiskSpaceProbe diskProbe;

  /// 测试缝：替换最终 rename（模拟 Windows 文件被占用等失败）。
  final Future<void> Function(File source, String destination)? renameFile;

  DartDirectorySaver({
    required this.platformName,
    required this.defaultDirectoryPath,
    this.defaultDescription = '下载/PiliPlus',
    this.pickDirectoryPath,
    DiskSpaceProbe diskProbe = const PlatformDiskSpaceProbe(),
    this.renameFile,
  }) : diskProbe = diskProbe;

  @override
  bool get supportsDirectoryPicking => pickDirectoryPath != null;

  @override
  Future<MuxSaveLocation> defaultLocation() async {
    final dirPath = await defaultDirectoryPath();
    return MuxSaveLocation(
      id: 'default',
      kind: 'directory',
      description: defaultDescription,
      path: dirPath,
    );
  }

  @override
  Future<MuxPickResult> pickLocation({String? initialDirectory}) async {
    final picker = pickDirectoryPath;
    if (picker == null) return const MuxPickResult.cancel();
    final picked = await picker();
    if (picked == null || picked.isEmpty) {
      return const MuxPickResult.cancel();
    }
    return MuxPickResult(
      location: MuxSaveLocation(
        id: 'dir:$picked',
        kind: 'directory',
        description: picked,
        path: picked,
        userPicked: true,
      ),
    );
  }

  @override
  Future<MuxLocationProbe> probeLocation(MuxSaveLocation location) async {
    final dirPath = location.path;
    if (dirPath == null || dirPath.isEmpty) {
      return const MuxLocationProbe(
        available: false,
        code: 'targetNotWritable',
        message: '保存目录无效',
      );
    }
    File? probeFile;
    try {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      probeFile = File(
        p.join(
          dirPath,
          '.piliplus-write-test-$pid-${DateTime.now().microsecondsSinceEpoch}',
        ),
      );
      await probeFile.writeAsString('ok', flush: true);
      await probeFile.delete();
      probeFile = null;
      final free = await diskProbe.freeBytes(dirPath);
      return MuxLocationProbe(
        available: true,
        freeBytes: free < 0 ? null : free,
      );
    } catch (_) {
      try {
        if (probeFile != null && probeFile.existsSync()) {
          await probeFile.delete();
        }
      } catch (_) {}
      return const MuxLocationProbe(
        available: false,
        code: 'targetNotWritable',
        message: '保存目录不可写，请检查权限或选择其他位置',
      );
    }
  }

  @override
  Future<int> freeBytes(MuxSaveLocation location) async {
    final dirPath = location.path;
    if (dirPath == null || dirPath.isEmpty) return -1;
    return diskProbe.freeBytes(dirPath);
  }

  @override
  Future<MuxPermissionState> permissionState(MuxSaveLocation location) async {
    final probe = await probeLocation(location);
    return probe.available
        ? MuxPermissionState.granted
        : MuxPermissionState.unavailable;
  }

  @override
  Future<MuxPermissionState> requestPermission(MuxSaveLocation location) =>
      permissionState(location);

  @override
  Future<bool> openSettings() async => false;

  @override
  Future<MuxPublishOutcome> publish(MuxPublishRequest request) async {
    final dirPath = request.location.path;
    if (dirPath == null || dirPath.isEmpty) {
      return const MuxPublishOutcome.failed(
        errorCode: 'targetNotWritable',
        errorMessage: '保存目录无效',
      );
    }
    if (!MuxNaming.isSafeFileName(request.baseName)) {
      return const MuxPublishOutcome.failed(
        errorCode: 'missingName',
        errorMessage: '输出文件名无效',
      );
    }
    final dir = Directory(dirPath);
    if (!dir.existsSync()) {
      try {
        await dir.create(recursive: true);
      } catch (e) {
        return const MuxPublishOutcome.failed(
          errorCode: 'targetNotWritable',
          errorMessage: '保存目录不可写，请检查权限或选择其他位置',
        );
      }
    }
    final ext = request.extension;
    final staging = File(request.stagingPath);
    if (!staging.existsSync()) {
      return const MuxPublishOutcome.failed(
        errorCode: 'sourceMissing',
        errorMessage: '暂存成品不存在，请重新合并',
      );
    }
    final total = await staging.length();
    if (total <= 0) {
      return const MuxPublishOutcome.failed(
        errorCode: 'sourceEmpty',
        errorMessage: '暂存成品为空，请重新合并',
      );
    }

    bool exists(String fileName) => File(p.join(dirPath, fileName)).existsSync();

    String finalName;
    switch (request.conflictPolicy) {
      case MuxConflictPolicy.skip:
        final existing = '${request.baseName}.$ext';
        if (exists(existing)) {
          return MuxPublishOutcome.skipped(savedName: existing);
        }
        finalName = existing;
      case MuxConflictPolicy.rename:
        finalName = MuxNaming.uniqueFileName(
          base: request.baseName,
          ext: ext,
          exists: exists,
        );
      case MuxConflictPolicy.overwrite:
        finalName = '${request.baseName}.$ext';
    }

    if (request.isCancelled?.call() == true) {
      return const MuxPublishOutcome.canceled();
    }

    final tempFile = File(
      p.join(dirPath, '.piliplus-${request.jobId}.part'),
    );
    IOSink? sink;
    var written = 0;
    try {
      if (tempFile.existsSync()) {
        await tempFile.delete();
      }
      final out = tempFile.openWrite();
      sink = out;
      request.onProgress?.call(0, total);
      await for (final chunk in staging.openRead()) {
        if (request.isCancelled?.call() == true) {
          await out.close();
          sink = null;
          await _deleteIfExists(tempFile);
          return const MuxPublishOutcome.canceled();
        }
        out.add(chunk);
        written += chunk.length;
        request.onProgress?.call(written, total);
      }
      await out.flush();
      await out.close();
      sink = null;
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      await _deleteIfExists(tempFile);
      return _mapWriteError(e);
    }

    if (request.isCancelled?.call() == true) {
      await _deleteIfExists(tempFile);
      return const MuxPublishOutcome.canceled();
    }

    final finalFile = File(p.join(dirPath, finalName));
    if (request.conflictPolicy == MuxConflictPolicy.overwrite &&
        finalFile.existsSync()) {
      try {
        await finalFile.delete();
      } catch (_) {
        await _deleteIfExists(tempFile);
        return const MuxPublishOutcome.failed(
          errorCode: 'targetLocked',
          errorMessage: '同名文件正被其他程序占用，无法覆盖，请关闭后重试或改用自动重命名',
        );
      }
    }

    try {
      final rename = renameFile;
      if (rename != null) {
        await rename(tempFile, finalFile.path);
      } else {
        await tempFile.rename(finalFile.path);
      }
    } catch (e) {
      await _deleteIfExists(tempFile);
      final mapped = _mapWriteError(e);
      if (mapped.errorCode == 'insufficientSpace' ||
          mapped.errorCode == 'targetNotWritable') {
        return mapped;
      }
      return const MuxPublishOutcome.failed(
        errorCode: 'targetLocked',
        errorMessage: '目标文件被占用或无法写入，请关闭占用程序后重试',
      );
    }

    return MuxPublishOutcome.saved(
      savedName: finalName,
      savedPath: finalFile.path,
    );
  }

  static Future<void> _deleteIfExists(File file) async {
    try {
      if (file.existsSync()) await file.delete();
    } catch (_) {}
  }

  MuxPublishOutcome _mapWriteError(Object error) {
    if (error is FileSystemException) {
      final code = error.osError?.errorCode;
      if (code == 28 || code == 112 || code == 39) {
        return const MuxPublishOutcome.failed(
          errorCode: 'insufficientSpace',
          errorMessage: '存储空间不足，无法写入临时文件',
        );
      }
      if (code == 5 || code == 13 || code == 1) {
        return const MuxPublishOutcome.failed(
          errorCode: 'targetNotWritable',
          errorMessage: '保存目录不可写，请检查权限或选择其他位置',
        );
      }
      final msg = error.message;
      if (msg.contains('space') || msg.contains('Space')) {
        return const MuxPublishOutcome.failed(
          errorCode: 'insufficientSpace',
          errorMessage: '存储空间不足，无法写入临时文件',
        );
      }
    }
    return MuxPublishOutcome.failed(
      errorCode: 'publishFailed',
      errorMessage: '保存失败：$error',
    );
  }
}
