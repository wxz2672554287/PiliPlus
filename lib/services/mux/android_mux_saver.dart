import 'dart:async';

import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:PiliPlus/utils/permission_handler.dart' as perm;
import 'package:flutter/services.dart';

/// Android 原生桥：SDK 版本、旧存储权限、MediaStore/SAF 发布与空间探测。
abstract class AndroidMuxBridge {
  Future<int> sdkInt();

  Future<MuxPermissionState> checkLegacyStoragePermission();

  Future<MuxPermissionState> requestLegacyStoragePermission();

  Future<bool> openAppSettings();

  /// 打开系统目录选择器（ACTION_OPEN_DOCUMENT_TREE），null 表示取消。
  /// 返回 {uri, name}；原生侧持久化读写授权。
  Future<Map<String, dynamic>?> pickTree();

  /// 当前已持久化目录：{present, valid, uri, name}。
  Future<Map<String, dynamic>> currentTree();

  Future<void> clearTree();

  /// 返回 {status: saved|skipped|failed|needsPermission|canceled,
  /// savedName, uri, code, message}。
  Future<Map<String, dynamic>> publishToDownloads({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  });

  Future<Map<String, dynamic>> publishToTree({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  });

  /// 请求中止原生复制循环（清理未完成 .part / IS_PENDING 行）。
  Future<void> cancelPublish(String jobId);

  Future<int> freeSpace(String path);
}

/// MethodChannel + permission_handler 的真实实现。
class MethodChannelAndroidMuxBridge implements AndroidMuxBridge {
  static const MethodChannel _channel = MethodChannel('piliplus/mux_save');

  @override
  Future<int> sdkInt() async {
    try {
      return await _channel.invokeMethod<int>('getSdkInt') ?? 0;
    } catch (_) {
      return 0;
    }
  }

  MuxPermissionState _map(perm.PermissionStatus status) {
    if (status.isGranted || status.isLimited || status.isProvisional) {
      return MuxPermissionState.granted;
    }
    if (status.isPermanentlyDenied) {
      return MuxPermissionState.permanentlyDenied;
    }
    return MuxPermissionState.denied;
  }

  @override
  Future<MuxPermissionState> checkLegacyStoragePermission() async {
    try {
      return _map(await perm.Permission.storage.status);
    } catch (_) {
      return MuxPermissionState.denied;
    }
  }

  @override
  Future<MuxPermissionState> requestLegacyStoragePermission() async {
    try {
      return _map(await perm.Permission.storage.request());
    } catch (_) {
      return MuxPermissionState.denied;
    }
  }

  @override
  Future<bool> openAppSettings() async {
    try {
      return await perm.openAppSettings();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<Map<String, dynamic>?> pickTree() async {
    final result = await _channel.invokeMethod<Map>('pickDirectory');
    return result?.cast<String, dynamic>();
  }

  @override
  Future<Map<String, dynamic>> currentTree() async {
    try {
      final result = await _channel.invokeMethod<Map>('checkTree');
      return result?.cast<String, dynamic>() ?? {'present': false};
    } catch (_) {
      return {'present': false};
    }
  }

  @override
  Future<void> clearTree() async {
    try {
      await _channel.invokeMethod<void>('clearTree');
    } catch (_) {}
  }

  @override
  Future<Map<String, dynamic>> publishToDownloads({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  }) async {
    final result = await _channel.invokeMethod<Map>('publishToDownloads', {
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
  Future<Map<String, dynamic>> publishToTree({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  }) async {
    final result = await _channel.invokeMethod<Map>('publishToTree', {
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
  Future<void> cancelPublish(String jobId) async {
    try {
      await _channel.invokeMethod<void>('cancelPublish', {'jobId': jobId});
    } catch (_) {}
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
}

/// Android 保存适配：
/// - API 29+：MediaStore Downloads（Download/PiliPlus，IS_PENDING=1），无需权限；
/// - API <=28：申请 WRITE_EXTERNAL_STORAGE，写公共下载目录并通知媒体扫描；
/// - SAF：ACTION_OPEN_DOCUMENT_TREE 选择目录并持久化授权，撤销后走 needsPermission。
class AndroidMuxSaver implements MuxSaver {
  final AndroidMuxBridge bridge;

  AndroidMuxSaver({required this.bridge});

  @override
  String get platformName => 'android';

  @override
  bool get supportsDirectoryPicking => true;

  @override
  Future<MuxSaveLocation> defaultLocation() async {
    return const MuxSaveLocation(
      id: 'mediastore-downloads',
      kind: 'downloads',
      description: '下载/PiliPlus',
    );
  }

  @override
  Future<MuxPickResult> pickLocation({String? initialDirectory}) async {
    final result = await bridge.pickTree();
    if (result == null) return const MuxPickResult.cancel();
    final uri = result['uri'] as String?;
    if (uri == null || uri.isEmpty) return const MuxPickResult.cancel();
    final name = (result['name'] as String?)?.trim();
    return MuxPickResult(
      location: MuxSaveLocation(
        id: 'tree:$uri',
        kind: 'tree',
        description: '已选目录：${name == null || name.isEmpty ? uri : name}',
        path: uri,
        userPicked: true,
      ),
    );
  }

  @override
  Future<MuxLocationProbe> probeLocation(MuxSaveLocation location) async {
    if (location.kind == 'tree') {
      final tree = await bridge.currentTree();
      final uri = location.path;
      final valid =
          tree['present'] == true &&
          tree['valid'] == true &&
          (tree['uri'] == null || tree['uri'] == uri);
      if (!valid) {
        return MuxLocationProbe(
          available: true,
          freeBytes: null,
          code: 'safPermissionRevoked',
          message: muxErrorText('safPermissionRevoked', null),
        );
      }
    }
    final free = await bridge.freeSpace(location.path ?? '');
    return MuxLocationProbe(
      available: true,
      freeBytes: free < 0 ? null : free,
    );
  }

  @override
  Future<int> freeBytes(MuxSaveLocation location) =>
      bridge.freeSpace(location.path ?? '');

  @override
  Future<MuxPermissionState> permissionState(MuxSaveLocation location) async {
    if (location.kind == 'tree') {
      final tree = await bridge.currentTree();
      final valid =
          tree['present'] == true &&
          tree['valid'] == true &&
          (tree['uri'] == null || tree['uri'] == location.path);
      return valid ? MuxPermissionState.granted : MuxPermissionState.revoked;
    }
    final sdk = await bridge.sdkInt();
    // API 29+ 使用 MediaStore 无需存储权限。
    if (sdk >= 29) return MuxPermissionState.granted;
    return bridge.checkLegacyStoragePermission();
  }

  @override
  Future<MuxPermissionState> requestPermission(MuxSaveLocation location) async {
    if (location.kind == 'tree') {
      // SAF 授权已撤销时无法重新请求旧树，只能让用户重新选择目录。
      return permissionState(location);
    }
    final sdk = await bridge.sdkInt();
    if (sdk >= 29) return MuxPermissionState.granted;
    return bridge.requestLegacyStoragePermission();
  }

  @override
  Future<bool> openSettings() => bridge.openAppSettings();

  @override
  Future<MuxPublishOutcome> publish(MuxPublishRequest request) async {
    final location = request.location;
    if (location.kind != 'tree') {
      final sdk = await bridge.sdkInt();
      final state = sdk >= 29
          ? MuxPermissionState.granted
          : await bridge.checkLegacyStoragePermission();
      if (state == MuxPermissionState.permanentlyDenied) {
        return MuxPublishOutcome.needsPermission(
          errorCode: 'permissionPermanentlyDenied',
          errorMessage: muxErrorText('permissionPermanentlyDenied', null),
          permanentlyDenied: true,
        );
      }
      if (state == MuxPermissionState.denied) {
        final requested = await requestPermission(location);
        if (requested != MuxPermissionState.granted) {
          return MuxPublishOutcome.needsPermission(
            errorCode: requested == MuxPermissionState.permanentlyDenied
                ? 'permissionPermanentlyDenied'
                : 'permissionDenied',
            errorMessage: muxErrorText(
              requested == MuxPermissionState.permanentlyDenied
                  ? 'permissionPermanentlyDenied'
                  : 'permissionDenied',
              null,
            ),
            permanentlyDenied:
                requested == MuxPermissionState.permanentlyDenied,
          );
        }
      } else if (state != MuxPermissionState.granted) {
        return MuxPublishOutcome.needsPermission(
          errorCode: 'permissionDenied',
          errorMessage: muxErrorText('permissionDenied', null),
        );
      }
    } else {
      final state = await permissionState(location);
      if (state != MuxPermissionState.granted) {
        return MuxPublishOutcome.needsPermission(
          errorCode: 'safPermissionRevoked',
          errorMessage: muxErrorText('safPermissionRevoked', null),
        );
      }
    }
    if (request.isCancelled?.call() == true) {
      return const MuxPublishOutcome.canceled();
    }
    var cancelSent = false;
    final timer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (!cancelSent &&
          request.isCancelled?.call() == true) {
        cancelSent = true;
        unawaited(bridge.cancelPublish(request.jobId));
      }
    });
    try {
      final map = location.kind == 'tree'
          ? await bridge.publishToTree(
              jobId: request.jobId,
              stagingPath: request.stagingPath,
              fileName: request.displayName,
              mimeType: request.mimeType,
              conflictPolicy: request.conflictPolicy.name,
            )
          : await bridge.publishToDownloads(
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
        errorMessage: '保存到系统下载目录失败：$e',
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
          savedName: (map['savedName'] ?? map['displayName']) as String?,
          savedPath: (map['savedPath'] ?? map['uri']) as String?,
        );
      case 'skipped':
        return MuxPublishOutcome.skipped(savedName: map['savedName'] as String?);
      case 'canceled':
      case 'cancelled':
        return const MuxPublishOutcome.canceled();
      case 'needsPermission':
        return MuxPublishOutcome.needsPermission(
          errorCode: map['code'] as String? ?? 'permissionDenied',
          errorMessage: map['message'] as String?,
          permanentlyDenied: map['permanentlyDenied'] == true,
        );
      default:
        return MuxPublishOutcome.failed(
          errorCode: map['code'] as String? ?? 'publishFailed',
          errorMessage: map['message'] as String? ?? '保存失败',
        );
    }
  }
}
