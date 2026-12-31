import 'dart:async';
import 'dart:io';

import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';
import 'package:PiliPlus/services/download/download_manager.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

typedef _Result = ({DownloadStatus status, Object? error});

Dio _testDio() {
  final dio = Dio(
    BaseOptions(
      responseType: ResponseType.stream,
      validateStatus: (_) => true,
    ),
  );
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        if (options.path.startsWith('https://127.0.0.1:')) {
          options.path = 'http://${options.path.substring('https://'.length)}';
        }
        handler.next(options);
      },
    ),
  );
  return dio;
}

String _urlOf(HttpServer server) => 'http://127.0.0.1:${server.port}/video.m4s';

(int start, int? end)? _parseRange(String? header) {
  if (header == null) return null;
  final match = RegExp(r'^bytes=(\d+)-(\d*)$').firstMatch(header);
  if (match == null) return null;
  return (
    int.parse(match.group(1)!),
    match.group(2)!.isEmpty ? null : int.parse(match.group(2)!),
  );
}

/// 模拟 Akamai：拒绝开放式 Range；可选拒绝 HEAD；可强制更小分段以覆盖续拉循环。
Future<HttpServer> _startAkamaiLikeServer(
  List<String> log,
  List<int> data, {
  bool allowHead = true,
  int? maxSegmentBytes,
}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((req) async {
    try {
      final range = req.headers.value(HttpHeaders.rangeHeader);
      log.add('${req.method} $range');
      if (req.method == 'HEAD') {
        if (!allowHead) {
          req.response.statusCode = 403;
          await req.response.close();
          return;
        }
        req.response.headers.contentLength = data.length;
        await req.response.close();
        return;
      }
      final parsed = _parseRange(range);
      if (parsed == null || parsed.$2 == null) {
        // 与真实 Akamai 一致：无 Range 或开放式 bytes=0- 返回 403。
        req.response.statusCode = 403;
        await req.response.close();
        return;
      }
      var start = parsed.$1;
      var end = parsed.$2!;
      if (start >= data.length) {
        req.response.statusCode = 416;
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */${data.length}',
        );
        await req.response.close();
        return;
      }
      if (end >= data.length) end = data.length - 1;
      if (maxSegmentBytes != null && end - start + 1 > maxSegmentBytes) {
        end = start + maxSegmentBytes - 1;
      }
      final chunk = data.sublist(start, end + 1);
      req.response.statusCode = 206;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/${data.length}',
      );
      req.response.headers.contentLength = chunk.length;
      req.response.add(chunk);
      await req.response.close();
    } catch (_) {
      try {
        await req.response.close();
      } catch (_) {}
    }
  });
  return server;
}

Future<_Result> _runDownload(
  String url,
  String path, {
  bool akamai = true,
  int akamaiChunkSize = DownloadManager.akamaiRangeChunkSize,
}) async {
  final done = Completer<void>();
  Object? error;
  final manager = DownloadManager(
    url: url,
    path: path,
    onReceiveProgress: null,
    onDone: ([e]) {
      error = e;
      if (!done.isCompleted) done.complete();
    },
    dio: _testDio(),
    isAkamaiUrl: akamai ? (_) => true : null,
    akamaiChunkSize: akamaiChunkSize,
  );
  await done.future.timeout(const Duration(seconds: 15));
  await manager.task;
  return (status: manager.status, error: error);
}

void main() {
  group('Akamai 有界 Range 计算', () {
    test('buildRequestHeaders 支持有界 range 且保持开放式默认行为', () {
      final input = {'range': 'bytes=0-9', 'user-agent': 'x'};
      final bounded = DownloadManager.buildRequestHeaders(
        input,
        0,
        rangeEnd: 4194303,
      );
      expect(bounded['range'], 'bytes=0-4194303');
      expect(bounded['accept-encoding'], 'identity');
      expect(bounded['user-agent'], 'x');
      expect(input['range'], 'bytes=0-9');

      final second = DownloadManager.buildRequestHeaders(
        input,
        4194304,
        rangeEnd: 8388607,
      );
      expect(second['range'], 'bytes=4194304-8388607');

      final open = DownloadManager.buildRequestHeaders(input, 500);
      expect(open['range'], 'bytes=500-');
    });

    test('buildAkamaiRangeEnd：无 total 用 4 MiB 窗口，有 total 截断到末尾', () {
      expect(DownloadManager.akamaiRangeChunkSize, 4194304);
      expect(DownloadManager.buildAkamaiRangeEnd(0, null), 4194303);
      expect(DownloadManager.buildAkamaiRangeEnd(0, 1000), 999);
      expect(
        DownloadManager.buildAkamaiRangeEnd(4194304, 10 * 1024 * 1024),
        8388607,
      );
      expect(
        DownloadManager.buildAkamaiRangeEnd(9 * 1024 * 1024, 10 * 1024 * 1024),
        10 * 1024 * 1024 - 1,
      );
      // 服务端只接受 4 字节窗口（测试注入）时同样正确。
      expect(DownloadManager.buildAkamaiRangeEnd(0, 300, chunkSize: 4), 3);
      expect(DownloadManager.buildAkamaiRangeEnd(296, 300, chunkSize: 4), 299);
    });
  });

  group('DownloadManager Akamai 有界 Range 分段续拉', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('dl_akamai_test_');
    });

    tearDown(() async {
      if (tmp.existsSync()) await tmp.delete(recursive: true);
    });

    test('HEAD 探测到 total 后首次即发送有界 Range(bytes=0-total-1) 并完成', () async {
      final data = '0123456789'.codeUnits;
      final log = <String>[];
      final server = await _startAkamaiLikeServer(log, data);
      addTearDown(() => server.close(force: true));
      final file = File(p.join(tmp.path, 'video.m4s'));
      final res = await _runDownload(_urlOf(server), file.path);
      expect(res.status, DownloadStatus.completed);
      expect(res.error, isNull);
      expect(await file.readAsString(), '0123456789');
      expect(log, ['HEAD null', 'GET bytes=0-9']);
    });

    test('HEAD 被 Akamai 403 拒绝时回退为无 total 的 4 MiB 有界窗口', () async {
      final data = '0123456789'.codeUnits;
      final log = <String>[];
      final server = await _startAkamaiLikeServer(log, data, allowHead: false);
      addTearDown(() => server.close(force: true));
      final file = File(p.join(tmp.path, 'video.m4s'));
      final res = await _runDownload(_urlOf(server), file.path);
      expect(res.status, DownloadStatus.completed);
      expect(res.error, isNull);
      expect(await file.readAsString(), '0123456789');
      expect(log, ['HEAD null', 'GET bytes=0-4194303']);
    });

    test('本地已有前缀时从 received 起按有界 Range 续传，并续拉服务端截短的分段', () async {
      final data = '0123456789'.codeUnits;
      final log = <String>[];
      final server = await _startAkamaiLikeServer(
        log,
        data,
        maxSegmentBytes: 3,
      );
      addTearDown(() => server.close(force: true));
      final file = File(p.join(tmp.path, 'video.m4s'));
      await file.writeAsString('0123');
      final res = await _runDownload(_urlOf(server), file.path);
      expect(res.status, DownloadStatus.completed);
      expect(res.error, isNull);
      expect(await file.readAsString(), '0123456789');
      expect(log, [
        'HEAD null',
        'GET bytes=4-9',
        'GET bytes=7-9',
      ]);
    });

    test('本地已完整（长度等于 HEAD total）时直接完成且不再发 GET', () async {
      final data = '0123456789'.codeUnits;
      final log = <String>[];
      final server = await _startAkamaiLikeServer(log, data);
      addTearDown(() => server.close(force: true));
      final file = File(p.join(tmp.path, 'video.m4s'));
      await file.writeAsString('0123456789');
      final res = await _runDownload(_urlOf(server), file.path);
      expect(res.status, DownloadStatus.completed);
      expect(res.error, isNull);
      expect(log, ['HEAD null']);
    });

    test('本地比服务端更长时与 416 路径一致：截断重下一次', () async {
      final data = '0123456789'.codeUnits;
      final log = <String>[];
      final server = await _startAkamaiLikeServer(log, data);
      addTearDown(() => server.close(force: true));
      final file = File(p.join(tmp.path, 'video.m4s'));
      await file.writeAsString('0123456789EXTRA');
      final res = await _runDownload(_urlOf(server), file.path);
      expect(res.status, DownloadStatus.completed);
      expect(res.error, isNull);
      expect(await file.readAsString(), '0123456789');
      expect(log, ['HEAD null', 'GET bytes=0-9']);
    });

    test('超过 64 段的大文件不会被原 64 段上限截断（4 字节注入分段模拟 75 段）', () async {
      final data = List<int>.generate(300, (i) => i % 256);
      final log = <String>[];
      final server = await _startAkamaiLikeServer(log, data);
      addTearDown(() => server.close(force: true));
      final file = File(p.join(tmp.path, 'video.m4s'));
      final res = await _runDownload(
        _urlOf(server),
        file.path,
        akamaiChunkSize: 4,
      );
      expect(res.status, DownloadStatus.completed);
      expect(res.error, isNull);
      expect(await file.readAsBytes(), data);
      expect(log.length, 1 + 75);
      expect(log.first, 'HEAD null');
      expect(log[1], 'GET bytes=0-3');
      expect(log.last, 'GET bytes=296-299');
    });
  });
}
