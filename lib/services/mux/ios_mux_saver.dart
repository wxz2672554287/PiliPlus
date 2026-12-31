import 'dart:async';

import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:flutter/services.dart';

/// iOS 原生桥：Documents/PiliPlus 传递、UIDocumentPicker 目录选择（security-scoped bookmark）、
/// 发布与空间探测。
abstract class IOSMuxBridge {
  Future<String> documentsPiliPlusPath();

  Future<int> freeSpace(String path);

  /// 弹出 UIDocumentPicker 选择文件夹；取消返回 null；成功返回 {id, name}（id 为书签标识）。
  Future<Map<String, dynamic>?> pickDirectory();

  /// 校验书签：{status: valid|stale|missing|revoked}。
  Future<Map<String, dynamic>> authorization(String bookmarkId);

  /// 导出到 Documents/PiliPlus；返回 {status, savedName, savedPath, code, message}。
  Future<Map<String, dynamic>> publishToDocuments({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  });

  /// 导出到 UIDocumentPicker 选定目录（security-scoped）；返回同上。
  Future<Map<String, dynamic>> publishToPicked({
    required String jobId,
    required String bookmarkId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  });

  Future<void> cancelPublish(String jobId);

  Future<bool> openSettings();
}

class MethodChannelIOSMuxBridge implements IOSMuxBridge {
  static const MethodChannel _channel = MethodChannel('piliplus/mux_save');

  @override
  Future<String> documentsPiliPlusPath() async {
    try {
      return await _channel.invokeMethod<String>('iosDocumentsPath') ?? '';
    } catch (_) {
      return '';
    }
  }

  @override
  Future<int> freeSpace(String path) async {
    try {
      return await _channel.invokeMethod<int>('getFreeSpace', {
            'path': path,
          }) ??
          -1;
    } catch (_) {
      return -1;
    }
  }

  @override
  Future<Map<String, dynamic>?> pickDirectory() async {
    final result = await _channel.invokeMethod<Map>('pickDirectory');
    return result?.cast<String, dynamic>();
  }

  @override
  Future<Map<String, dynamic>> authorization(String bookmarkId) async {
    try {
      final result = await _channel.invokeMethod<Map>('checkBookmark', {
        'bookmarkId': bookmarkId,
      });
      return result?.cast<String, dynamic>() ?? {'status': 'missing'};
    } catch (_) {
      return {'status': 'missing'};
    }
  }

  @override
  Future<Map<String, dynamic>> publishToDocuments({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  }) async {
    final result = await _channel.invokeMethod<Map>('publishToDocuments', {
      'jobId': jobId,
      'stagingPath': stagingPath,
      'fileName': fileName,
      'mimeType': mimeType,
      'conflictPolicy': conflictPolicy,
    });
    return result?.cast<String, dynamic>() ??
        {'status': 'failed', 'code': 'publishFailed', 'message': '原生发布接口无响应'};
  }

  @override
  Future<Map<String, dynamic>> publishToPicked({
    required String jobId,
    required String bookmarkId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  }) async {
    final result = await _channel.invokeMethod<Map>('publishToPicked', {
      'jobId': jobId,
      'bookmarkId': bookmarkId,
      'stagingPath': stagingPath,
      'fileName': fileName,
      'mimeType': mimeType,
      'conflictPolicy': conflictPolicy,
    });
    return result?.cast<String, dynamic>() ??
        {'status': 'failed', 'code': 'publishFailed', 'message': '原生发布接口无响应'};
  }

  @override
  Future<void> cancelPublish(String jobId) async {
    try {
      await _channel.invokeMethod<void>('cancelPublish', {'jobId': jobId});
    } catch (_) {}
  }

  @override
  Future<bool> openSettings() async {
    try {
      return await _channel.invokeMethod<bool>('openSettings') ?? false;
    } catch (_) {
      return false;
    }
  }
}

/// iOS 保存适配：
/// - 默认 Documents/PiliPlus（Info.plist 开启 UIFileSharingEnabled 与
///   LSSupportsOpeningDocumentsInPlace 后出现在“文件”App）；
/// - 可选 UIDocumentPicker 导出到用户指定目录（security-scoped bookmark）；
/// - 选择器取消不算失败；书签失效/授权被撤销 → needsPermission（pickedAuthInvalid）。
class IOSMuxSaver implements MuxSaver {
  final IOSMuxBridge bridge;

  IOSMuxSaver({required this.bridge});

  @override
  String get platformName => 'ios';

  @override
  bool get supportsDirectoryPicking => true;

  @override
  Future<MuxSaveLocation> defaultLocation() async {
    final path = await bridge.documentsPiliPlusPath();
    return MuxSaveLocation(
      id: 'documents',
      kind: 'documents',
      description: '文件 App/PiliPlus',
      path: path.isEmpty ? null : path,
    );
  }

  @override
  Future<MuxPickResult> pickLocation({String? initialDirectory}) async {
    final result = await bridge.pickDirectory();
    if (result == null) return const MuxPickResult.cancel();
    final bookmarkId =
        (result['id'] ?? result['bookmarkId']) as String?;
    if (bookmarkId == null || bookmarkId.isEmpty) {
      return const MuxPickResult.cancel();
    }
    final name = (result['name'] as String?)?.trim();
    return MuxPickResult(
      location: MuxSaveLocation(
        id: 'bookmark:$bookmarkId',
        kind: 'picked',
        description: '已选文件夹：${name == null || name.isEmpty ? '外部目录' : name}',
        path: bookmarkId,
        userPicked: true,
      ),
    );
  }

  @override
  Future<MuxLocationProbe> probeLocation(MuxSaveLocation location) async {
    try {
      final path = location.kind == 'documents'
          ? (location.path?.isNotEmpty == true
              ? location.path!
              : await bridge.documentsPiliPlusPath())
          : '';
      final free = await bridge.freeSpace(path);
      return MuxLocationProbe(
        available: true,
        freeBytes: free < 0 ? null : free,
      );
    } catch (_) {
      return const MuxLocationProbe(
        available: false,
        code: 'targetNotWritable',
        message: '无法访问保存目录',
      );
    }
  }

  @override
  Future<int> freeBytes(MuxSaveLocation location) async {
    final path = location.kind == 'documents'
        ? (location.path ?? '')
        : '';
    return bridge.freeSpace(path);
  }

  @override
  Future<MuxPermissionState> permissionState(MuxSaveLocation location) async {
    if (location.kind != 'picked') return MuxPermissionState.granted;
    final bookmarkId = location.path;
    if (bookmarkId == null || bookmarkId.isEmpty) {
      return MuxPermissionState.revoked;
    }
    try {
      final auth = await bridge.authorization(bookmarkId);
      final status = auth['status'] as String? ?? 'missing';
      return status == 'valid'
          ? MuxPermissionState.granted
          : MuxPermissionState.revoked;
    } catch (_) {
      return MuxPermissionState.revoked;
    }
  }

  @override
  Future<MuxPermissionState> requestPermission(MuxSaveLocation location) =>
      permissionState(location);

  @override
  Future<bool> openSettings() => bridge.openSettings();

  @override
  Future<MuxPublishOutcome> publish(MuxPublishRequest request) async {
    final location = request.location;
    if (location.kind == 'picked') {
      final state = await permissionState(location);
      if (state != MuxPermissionState.granted) {
        return MuxPublishOutcome.needsPermission(
          errorCode: 'pickedAuthInvalid',
          errorMessage: muxErrorText('pickedAuthInvalid', null),
        );
      }
    }
    if (request.isCancelled?.call() == true) {
      return const MuxPublishOutcome.canceled();
    }
    var cancelSent = false;
    final timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!cancelSent && request.isCancelled?.call() == true) {
        cancelSent = true;
        unawaited(bridge.cancelPublish(request.jobId));
      }
    });
    try {
      final map = location.kind == 'picked'
          ? await bridge.publishToPicked(
              jobId: request.jobId,
              bookmarkId: location.path ?? '',
              stagingPath: request.stagingPath,
              fileName: request.displayName,
              mimeType: request.mimeType,
              conflictPolicy: request.conflictPolicy.name,
            )
          : await bridge.publishToDocuments(
              jobId: request.jobId,
              stagingPath: request.stagingPath,
              fileName: request.displayName,
              mimeType: request.mimeType,
              conflictPolicy: request.conflictPolicy.name,
            );
      return _outcomeFromMap(map);
    } catch (e) {
      return MuxPublishOutcome.failed(
        errorCode: 'publishFailed',
        errorMessage: '导出到文件失败：$e',
      );
    } finally {
      timer.cancel();
    }
  }

  static MuxPublishOutcome _outcomeFromMap(Map<String, dynamic> map) {
    final status = map['status'] as String?;
    switch (status) {
      case 'saved':
        return MuxPublishOutcome.saved(
          savedName: map['savedName'] as String?,
          savedPath: map['savedPath'] as String?,
        );
      case 'skipped':
        return MuxPublishOutcome.skipped(savedName: map['savedName'] as String?);
      case 'canceled':
      case 'cancelled':
        return const MuxPublishOutcome.canceled();
      case 'needsPermission':
        return MuxPublishOutcome.needsPermission(
          errorCode: map['code'] as String? ?? 'pickedAuthInvalid',
          errorMessage: map['message'] as String?,
        );
      default:
        return MuxPublishOutcome.failed(
          errorCode: map['code'] as String? ?? 'publishFailed',
          errorMessage: map['message'] as String? ?? '导出失败',
        );
    }
  }
}
