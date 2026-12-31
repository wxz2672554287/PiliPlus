import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/services/mux/android_mux_saver.dart';
import 'package:PiliPlus/services/mux/ios_mux_saver.dart';
import 'package:PiliPlus/services/mux/mux_disk.dart';
import 'package:PiliPlus/services/mux/mux_models.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class FakeAndroidBridge implements AndroidMuxBridge {
  int sdk = 29;
  MuxPermissionState legacy = MuxPermissionState.granted;
  MuxPermissionState requestResult = MuxPermissionState.granted;
  int legacyChecks = 0;
  int requestCalls = 0;
  bool settingsOpened = false;
  Map<String, dynamic>? pickResult;
  Map<String, dynamic> tree = {'present': false, 'valid': false};
  Map<String, dynamic> downloadsResult = {
    'status': 'saved',
    'savedName': 'fallback.mp4',
    'savedPath': 'content://downloads/1',
  };
  Map<String, dynamic> treeResult = {
    'status': 'saved',
    'savedName': 'tree.mp4',
    'savedPath': 'content://tree/1',
  };
  int free = 1024;
  final List<Map<String, dynamic>> downloadsCalls = [];
  final List<Map<String, dynamic>> treeCalls = [];
  final List<String> canceled = [];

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
  Future<Map<String, dynamic>?> pickTree() async => pickResult;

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
  }) async {
    downloadsCalls.add({
      'jobId': jobId,
      'stagingPath': stagingPath,
      'fileName': fileName,
      'mimeType': mimeType,
      'conflictPolicy': conflictPolicy,
    });
    return downloadsResult;
  }

  @override
  Future<Map<String, dynamic>> publishToTree({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  }) async {
    treeCalls.add({
      'jobId': jobId,
      'stagingPath': stagingPath,
      'fileName': fileName,
      'mimeType': mimeType,
      'conflictPolicy': conflictPolicy,
    });
    return treeResult;
  }

  @override
  Future<void> cancelPublish(String jobId) async {
    canceled.add(jobId);
  }

  @override
  Future<int> freeSpace(String path) async => free;
}

class FakeIOSBridge implements IOSMuxBridge {
  String docsPath = '/docs/PiliPlus';
  int free = 2048;
  Map<String, dynamic>? pickResult;
  Map<String, dynamic> auth = {'status': 'valid'};
  Map<String, dynamic> documentsResult = {
    'status': 'saved',
    'savedName': 'doc.mp4',
    'savedPath': '/docs/PiliPlus/doc.mp4',
  };
  Map<String, dynamic> pickedResult = {
    'status': 'saved',
    'savedName': 'picked.mp4',
    'savedPath': '/picked/picked.mp4',
  };
  bool settingsOpened = false;
  final List<Map<String, dynamic>> docsCalls = [];
  final List<Map<String, dynamic>> pickedCalls = [];
  final List<String> canceled = [];

  @override
  Future<String> documentsPiliPlusPath() async => docsPath;

  @override
  Future<int> freeSpace(String path) async => free;

  @override
  Future<Map<String, dynamic>?> pickDirectory() async => pickResult;

  @override
  Future<Map<String, dynamic>> authorization(String bookmarkId) async => auth;

  @override
  Future<Map<String, dynamic>> publishToDocuments({
    required String jobId,
    required String stagingPath,
    required String fileName,
    required String mimeType,
    required String conflictPolicy,
  }) async {
    docsCalls.add({
      'jobId': jobId,
      'stagingPath': stagingPath,
      'fileName': fileName,
      'mimeType': mimeType,
      'conflictPolicy': conflictPolicy,
    });
    return documentsResult;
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
    pickedCalls.add({
      'jobId': jobId,
      'bookmarkId': bookmarkId,
      'stagingPath': stagingPath,
      'fileName': fileName,
      'mimeType': mimeType,
      'conflictPolicy': conflictPolicy,
    });
    return pickedResult;
  }

  @override
  Future<void> cancelPublish(String jobId) async {
    canceled.add(jobId);
  }

  @override
  Future<bool> openSettings() async {
    settingsOpened = true;
    return true;
  }
}

void main() {
  late Directory temp;
  late Directory target;
  late File staging;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('mux_saver_test_');
    target = Directory(p.join(temp.path, 'target'))..createSync(recursive: true);
    staging = File(p.join(temp.path, 'staging.bin'))
      ..writeAsBytesSync(List<int>.filled(128 * 1024, 0x5A));
  });

  tearDown(() {
    try {
      temp.deleteSync(recursive: true);
    } catch (_) {}
  });

  DartDirectorySaver saver({
    Future<String?> Function()? picker,
    Future<void> Function(File, String)? rename,
    DiskSpaceProbe? probe,
  }) => DartDirectorySaver(
    platformName: 'windows',
    defaultDirectoryPath: () async => target.path,
    pickDirectoryPath: picker ?? () async => null,
    diskProbe: probe ?? const StaticDiskSpaceProbe(fallback: 10 * 1024 * 1024 * 1024),
    renameFile: rename,
  );

  MuxPublishRequest request({
    String baseName = '名称',
    MuxConflictPolicy conflict = MuxConflictPolicy.rename,
    MuxSaveLocation? location,
    void Function(int, int)? onProgress,
    bool Function()? isCancelled,
    String container = 'mp4',
  }) => MuxPublishRequest(
    jobId: 'job-1',
    stagingPath: staging.path,
    baseName: baseName,
    container: container,
    conflictPolicy: conflict,
    location:
        location ??
        MuxSaveLocation(
          id: 'default',
          kind: 'directory',
          description: '下载/PiliPlus',
          path: target.path,
        ),
    onProgress: onProgress,
    isCancelled: isCancelled,
  );

  group('DartDirectorySaver (Windows/桌面)', () {
    test('默认位置与目录选择取消不算失败', () async {
      final s = saver(picker: () async => null);
      final loc = await s.defaultLocation();
      expect(loc.path, target.path);
      expect(loc.description, '下载/PiliPlus');
      final canceled = await s.pickLocation();
      expect(canceled.canceled, isTrue);
      expect(canceled.location, isNull);

      final picked = saver(picker: () async => p.join(temp.path, 'picked'));
      final result = await picked.pickLocation();
      expect(result.canceled, isFalse);
      expect(result.location!.path, p.join(temp.path, 'picked'));
      expect(result.location!.userPicked, isTrue);
    });

    test('发布写入 .part 后原子改名，完成后临时文件不残留', () async {
      final result = await saver().publish(request());
      expect(result.status, MuxPublishStatus.saved);
      expect(result.savedName, '名称.mp4');
      final saved = File(p.join(target.path, '名称.mp4'));
      expect(saved.existsSync(), isTrue);
      expect(saved.readAsBytesSync(), staging.readAsBytesSync());
      final leftovers = target
          .listSync()
          .where((e) => e.path.endsWith('.part'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('重名策略：自动重命名 (2) / 跳过 / 覆盖', () async {
      final existing = File(p.join(target.path, '名称.mp4'))
        ..writeAsStringSync('old');

      final renamed = await saver().publish(
        request(conflict: MuxConflictPolicy.rename),
      );
      expect(renamed.status, MuxPublishStatus.saved);
      expect(renamed.savedName, '名称 (2).mp4');
      expect(existing.readAsStringSync(), 'old');
      expect(
        File(p.join(target.path, '名称 (2).mp4')).readAsBytesSync(),
        staging.readAsBytesSync(),
      );

      final skipped = await saver().publish(
        request(conflict: MuxConflictPolicy.skip),
      );
      expect(skipped.status, MuxPublishStatus.skipped);
      expect(skipped.savedName, '名称.mp4');
      expect(existing.readAsStringSync(), 'old');

      final overwritten = await saver().publish(
        request(conflict: MuxConflictPolicy.overwrite),
      );
      expect(overwritten.status, MuxPublishStatus.saved);
      expect(overwritten.savedName, '名称.mp4');
      expect(existing.readAsBytesSync(), staging.readAsBytesSync());
    });

    test('发布中取消只删除自有 .part，不影响已有成品', () async {
      final existing = File(p.join(target.path, '名称 (2).mp4'))
        ..writeAsStringSync('keep');
      var cancelled = false;
      final result = await saver().publish(
        request(
          onProgress: (written, total) {
            if (written > 0) cancelled = true;
          },
          isCancelled: () => cancelled,
        ),
      );
      expect(result.status, MuxPublishStatus.canceled);
      expect(File(p.join(target.path, '名称.mp4')).existsSync(), isFalse);
      expect(existing.readAsStringSync(), 'keep');
      expect(
        target.listSync().where((e) => e.path.endsWith('.part')),
        isEmpty,
      );
    });

    test('目录不可写（路径是文件）时预检不可用且发布失败', () async {
      final blocker = File(p.join(temp.path, 'blocker'))..writeAsStringSync('x');
      final s = saver();
      final badLoc = MuxSaveLocation(
        id: 'bad',
        kind: 'directory',
        description: blocker.path,
        path: blocker.path,
      );
      final probe = await s.probeLocation(badLoc);
      expect(probe.available, isFalse);
      expect(probe.code, 'targetNotWritable');
      expect(probe.message, contains('不可写'));
      expect(await s.permissionState(badLoc), MuxPermissionState.unavailable);

      final outcome = await s.publish(request(location: badLoc));
      expect(outcome.status, MuxPublishStatus.failed);
      expect(outcome.errorCode, 'targetNotWritable');
    });

    test('目标被占用（rename 失败）→ targetLocked 且清理 .part', () async {
      final s = saver(
        rename: (source, dest) async {
          throw FileSystemException(
            'sharing violation',
            dest,
            const OSError('sharing violation', 32),
          );
        },
      );
      final outcome = await s.publish(request(baseName: '被占用'));
      expect(outcome.status, MuxPublishStatus.failed);
      expect(outcome.errorCode, 'targetLocked');
      expect(File(p.join(target.path, '被占用.mp4')).existsSync(), isFalse);
      final leftovers = target
          .listSync()
          .where((e) => e.path.endsWith('.part'))
          .toList();
      expect(leftovers, isEmpty);
    });

    test('空间不足（OS error 112/28）映射 insufficientSpace', () async {
      final s = saver(
        rename: (source, dest) async {
          throw FileSystemException(
            'disk full',
            dest,
            const OSError('disk full', 112),
          );
        },
      );
      final outcome = await s.publish(request());
      expect(outcome.status, MuxPublishStatus.failed);
      expect(outcome.errorCode, 'insufficientSpace');
      expect(outcome.errorMessage, contains('空间不足'));
    });

    test('freeBytes 使用注入探针且未知返回 -1', () async {
      final s = saver(
        probe: const StaticDiskSpaceProbe(freeByPrefix: {'C:\\': 12345}),
      );
      final loc = await s.defaultLocation();
      expect(await s.freeBytes(loc), 12345);
      final unknown = saver(probe: const StaticDiskSpaceProbe(fallback: -1));
      expect(await unknown.freeBytes(loc), -1);
    });
  });

  group('AndroidMuxSaver', () {
    final defaultLoc = const MuxSaveLocation(
      id: 'mediastore-downloads',
      kind: 'downloads',
      description: '下载/PiliPlus',
    );

    MuxPublishRequest androidRequest({
      MuxSaveLocation? location,
      MuxConflictPolicy conflict = MuxConflictPolicy.rename,
      String container = 'mp4',
      bool Function()? isCancelled,
    }) => MuxPublishRequest(
      jobId: 'job-a',
      stagingPath: staging.path,
      baseName: '名称',
      container: container,
      conflictPolicy: conflict,
      location: location ?? defaultLoc,
      isCancelled: isCancelled,
    );

    test('API 29+ MediaStore 无需存储权限，发布使用 Download/PiliPlus 参数', () async {
      final bridge = FakeAndroidBridge()
        ..sdk = 30
        ..legacy = MuxPermissionState.permanentlyDenied;
      final s = AndroidMuxSaver(bridge: bridge);
      expect(await s.permissionState(defaultLoc), MuxPermissionState.granted);
      expect(await s.requestPermission(defaultLoc), MuxPermissionState.granted);
      expect(bridge.legacyChecks, 0);
      expect(bridge.requestCalls, 0);

      final result = await s.publish(
        androidRequest(conflict: MuxConflictPolicy.skip, container: 'mkv'),
      );
      expect(result.status, MuxPublishStatus.saved);
      expect(bridge.downloadsCalls.single['fileName'], '名称.mkv');
      expect(bridge.downloadsCalls.single['mimeType'], 'video/x-matroska');
      expect(bridge.downloadsCalls.single['conflictPolicy'], 'skip');
      expect(bridge.downloadsCalls.single['stagingPath'], staging.path);
    });

    test('API <=28 权限三态：已授予/拒绝→申请授予/永久拒绝', () async {
      // 已授予
      final granted = FakeAndroidBridge()
        ..sdk = 28
        ..legacy = MuxPermissionState.granted;
      final s1 = AndroidMuxSaver(bridge: granted);
      expect(await s1.permissionState(defaultLoc), MuxPermissionState.granted);
      final r1 = await s1.publish(androidRequest());
      expect(r1.status, MuxPublishStatus.saved);
      expect(granted.downloadsCalls, hasLength(1));

      // 拒绝后申请被授予
      final deniedThenGrant = FakeAndroidBridge()
        ..sdk = 27
        ..legacy = MuxPermissionState.denied
        ..requestResult = MuxPermissionState.granted;
      final s2 = AndroidMuxSaver(bridge: deniedThenGrant);
      expect(await s2.permissionState(defaultLoc), MuxPermissionState.denied);
      final r2 = await s2.publish(androidRequest());
      expect(r2.status, MuxPublishStatus.saved);
      expect(deniedThenGrant.requestCalls, 1);
      expect(deniedThenGrant.downloadsCalls, hasLength(1));

      // 再次拒绝：保留任务（不调用发布）
      final denied = FakeAndroidBridge()
        ..sdk = 28
        ..legacy = MuxPermissionState.denied
        ..requestResult = MuxPermissionState.denied;
      final r3 = await AndroidMuxSaver(bridge: denied).publish(androidRequest());
      expect(r3.status, MuxPublishStatus.needsPermission);
      expect(r3.errorCode, 'permissionDenied');
      expect(denied.downloadsCalls, isEmpty);

      // 永久拒绝：引导去设置，任务保留
      final permanent = FakeAndroidBridge()
        ..sdk = 26
        ..legacy = MuxPermissionState.permanentlyDenied
        ..requestResult = MuxPermissionState.permanentlyDenied;
      final s4 = AndroidMuxSaver(bridge: permanent);
      final r4 = await s4.publish(androidRequest());
      expect(r4.status, MuxPublishStatus.needsPermission);
      expect(r4.errorCode, 'permissionPermanentlyDenied');
      expect(r4.permanentlyDenied, isTrue);
      expect(await s4.openSettings(), isTrue);
      expect(permanent.settingsOpened, isTrue);
      expect(permanent.requestCalls, 0);
    });

    test('SAF 选择取消不算失败；选中后返回已选目录', () async {
      final bridge = FakeAndroidBridge()..pickResult = null;
      final s = AndroidMuxSaver(bridge: bridge);
      final canceled = await s.pickLocation();
      expect(canceled.canceled, isTrue);

      bridge.pickResult = {
        'uri': 'content://tree/primary%3APili',
        'name': 'Pili',
      };
      final picked = await s.pickLocation();
      expect(picked.canceled, isFalse);
      expect(picked.location!.kind, 'tree');
      expect(picked.location!.path, 'content://tree/primary%3APili');
      expect(picked.location!.description, contains('Pili'));
    });

    test('SAF 授权有效/被撤销：发布前检查并保留任务', () async {
      final bridge = FakeAndroidBridge()
        ..tree = {
          'present': true,
          'valid': true,
          'uri': 'content://tree/pili',
        };
      final s = AndroidMuxSaver(bridge: bridge);
      final loc = MuxSaveLocation(
        id: 'tree:content://tree/pili',
        kind: 'tree',
        description: '已选目录：Pili',
        path: 'content://tree/pili',
        userPicked: true,
      );
      expect(await s.permissionState(loc), MuxPermissionState.granted);
      final ok = await s.publish(
        androidRequest(location: loc, container: 'flac'),
      );
      expect(ok.status, MuxPublishStatus.saved);
      expect(bridge.treeCalls, hasLength(1));
      expect(bridge.treeCalls.single['mimeType'], 'audio/flac');
      expect(bridge.treeCalls.single['fileName'], '名称.flac');

      bridge.tree = {'present': true, 'valid': false, 'uri': 'content://tree/pili'};
      expect(await s.permissionState(loc), MuxPermissionState.revoked);
      final revoked = await s.publish(androidRequest(location: loc));
      expect(revoked.status, MuxPublishStatus.needsPermission);
      expect(revoked.errorCode, 'safPermissionRevoked');
      expect(bridge.treeCalls, hasLength(1));
      expect((await s.probeLocation(loc)).message, contains('授权已失效'));
    });

    test('取消传播到原生 cancelPublish', () async {
      final bridge = FakeAndroidBridge();
      final s = AndroidMuxSaver(bridge: bridge);
      final result = await s.publish(
        androidRequest(isCancelled: () => true),
      );
      expect(result.status, MuxPublishStatus.canceled);
      expect(bridge.downloadsCalls, isEmpty);
      expect(bridge.canceled, isEmpty);
    });
  });

  group('IOSMuxSaver', () {
    final docsLoc = const MuxSaveLocation(
      id: 'documents',
      kind: 'documents',
      description: '文件 App/PiliPlus',
      path: '/docs/PiliPlus',
    );

    MuxPublishRequest iosRequest({
      MuxSaveLocation? location,
      bool Function()? isCancelled,
    }) => MuxPublishRequest(
      jobId: 'job-i',
      stagingPath: staging.path,
      baseName: '名称',
      container: 'mp4',
      conflictPolicy: MuxConflictPolicy.rename,
      location: location ?? docsLoc,
      isCancelled: isCancelled,
    );

    test('默认 Documents/PiliPlus；导出到 Documents', () async {
      final bridge = FakeIOSBridge();
      final s = IOSMuxSaver(bridge: bridge);
      final loc = await s.defaultLocation();
      expect(loc.kind, 'documents');
      expect(loc.path, '/docs/PiliPlus');
      expect(await s.permissionState(loc), MuxPermissionState.granted);
      final result = await s.publish(iosRequest());
      expect(result.status, MuxPublishStatus.saved);
      expect(result.savedName, 'doc.mp4');
      expect(bridge.docsCalls.single['fileName'], '名称.mp4');
      expect(bridge.docsCalls.single['stagingPath'], staging.path);
    });

    test('UIDocumentPicker 取消不算失败', () async {
      final bridge = FakeIOSBridge()..pickResult = null;
      final s = IOSMuxSaver(bridge: bridge);
      final result = await s.pickLocation();
      expect(result.canceled, isTrue);
      expect(result.location, isNull);
    });

    test('选择外部目录（bookmark）导出并传递 security-scoped bookmarkId', () async {
      final bridge = FakeIOSBridge()
        ..pickResult = {'id': 'bm-1', 'name': '我的文件夹'};
      final s = IOSMuxSaver(bridge: bridge);
      final picked = await s.pickLocation();
      expect(picked.canceled, isFalse);
      final loc = picked.location!;
      expect(loc.kind, 'picked');
      expect(loc.path, 'bm-1');
      expect(loc.description, contains('我的文件夹'));
      expect(await s.permissionState(loc), MuxPermissionState.granted);
      final result = await s.publish(iosRequest(location: loc));
      expect(result.status, MuxPublishStatus.saved);
      expect(bridge.pickedCalls.single['bookmarkId'], 'bm-1');
      expect(bridge.pickedCalls.single['fileName'], '名称.mp4');
    });

    test('书签失效/授权失效 → needsPermission pickedAuthInvalid 且不调用发布', () async {
      final bridge = FakeIOSBridge()
        ..pickResult = {'id': 'bm-2', 'name': '外部'}
        ..auth = {'status': 'stale'};
      final s = IOSMuxSaver(bridge: bridge);
      final loc = (await s.pickLocation()).location!;
      expect(await s.permissionState(loc), MuxPermissionState.revoked);
      final result = await s.publish(iosRequest(location: loc));
      expect(result.status, MuxPublishStatus.needsPermission);
      expect(result.errorCode, 'pickedAuthInvalid');
      expect(bridge.pickedCalls, isEmpty);
    });

    test('发布前已取消则不调用原生导出', () async {
      final bridge = FakeIOSBridge();
      final result = await IOSMuxSaver(
        bridge: bridge,
      ).publish(iosRequest(isCancelled: () => true));
      expect(result.status, MuxPublishStatus.canceled);
      expect(bridge.docsCalls, isEmpty);
    });

    test('原生返回失败/跳过/权限状态正确映射', () async {
      final bridge = FakeIOSBridge();
      final s = IOSMuxSaver(bridge: bridge);
      bridge.documentsResult = {
        'status': 'skipped',
        'savedName': '名称.mp4',
      };
      expect((await s.publish(iosRequest())).status, MuxPublishStatus.skipped);
      bridge.documentsResult = {
        'status': 'failed',
        'code': 'overwriteDenied',
        'message': '不能覆盖',
      };
      final failed = await s.publish(iosRequest());
      expect(failed.status, MuxPublishStatus.failed);
      expect(failed.errorCode, 'overwriteDenied');
      bridge.documentsResult = {
        'status': 'needsPermission',
        'code': 'pickedAuthInvalid',
      };
      final needs = await s.publish(iosRequest());
      expect(needs.status, MuxPublishStatus.needsPermission);
    });
  });
}
