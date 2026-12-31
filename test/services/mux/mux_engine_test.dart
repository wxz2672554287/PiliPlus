import 'package:flutter_test/flutter_test.dart';
import 'package:PiliPlus/services/mux/mux_engine.dart';
import 'package:PiliPlus/services/mux/native_mux_engine.dart';

Matcher throwsMuxCode(String code) => throwsA(
  isA<MuxException>().having((e) => e.code, 'code', code),
);

/// In-memory engine used only to assert the MuxEngine contract shape.
class _FakeMuxEngine implements MuxEngine {
  int writeCalls = 0;
  bool reportProgress = true;

  @override
  Future<void> mux({
    required List<String> inputPaths,
    required String outputPath,
    required String container,
    void Function(int writtenBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  }) async {
    writeCalls++;
    for (var i = 0; i <= 4; i++) {
      if (isCancelled?.call() ?? false) {
        throw const MuxException('canceled', 'canceled');
      }
      if (reportProgress) {
        onProgress?.call(i * 25, 100);
      }
    }
  }

  @override
  Future<MuxProbeResult> probe(String path) async {
    return const MuxProbeResult(
      hasVideo: true,
      hasAudio: true,
      duration: Duration(seconds: 2),
      videoCodecs: ['h264'],
      audioCodecs: ['aac'],
    );
  }
}

void main() {
  group('MuxProgressThrottle', () {
    test('default interval emits at most once per 200ms', () {
      final t = MuxProgressThrottle();
      expect(t.shouldEmit(0), isTrue);
      expect(t.shouldEmit(50), isFalse);
      expect(t.shouldEmit(199), isFalse);
      expect(t.shouldEmit(200), isTrue);
      expect(t.shouldEmit(399), isFalse);
      expect(t.shouldEmit(400), isTrue);
      expect(t.shouldEmit(401), isFalse);
    });

    test('supports custom interval and reset', () {
      final t = MuxProgressThrottle(intervalMs: 50);
      expect(t.shouldEmit(10), isTrue);
      expect(t.shouldEmit(59), isFalse);
      expect(t.shouldEmit(60), isTrue);
      t.reset();
      expect(t.shouldEmit(61), isTrue);
    });
  });

  group('NativeMuxEngine argument validation (pure Dart)', () {
    const engine = NativeMuxEngine();

    test('rejects empty inputPaths', () async {
      await expectLater(
        engine.mux(inputPaths: [], outputPath: 'out.mp4', container: 'mp4'),
        throwsMuxCode('invalid_argument'),
      );
    });

    test('rejects empty input path', () async {
      await expectLater(
        engine.mux(inputPaths: [' '], outputPath: 'out.mp4', container: 'mp4'),
        throwsMuxCode('invalid_argument'),
      );
    });

    test('rejects output path equal to an input path', () async {
      await expectLater(
        engine.mux(
          inputPaths: ['/tmp/same.mp4'],
          outputPath: '/tmp/same.mp4',
          container: 'mp4',
        ),
        throwsMuxCode('invalid_argument'),
      );
    });

    test('rejects empty outputPath and container', () async {
      await expectLater(
        engine.mux(inputPaths: ['/tmp/a.mp4'], outputPath: '', container: 'mp4'),
        throwsMuxCode('invalid_argument'),
      );
      await expectLater(
        engine.mux(inputPaths: ['/tmp/a.mp4'], outputPath: 'o.mp4', container: ''),
        throwsMuxCode('invalid_argument'),
      );
    });

    test('probe rejects empty path', () async {
      await expectLater(
        engine.probe(''),
        throwsMuxCode('invalid_argument'),
      );
    });
  });

  group('MuxEngine contract (fake)', () {
    test('emits progress and maps cancellation', () async {
      final fake = _FakeMuxEngine();
      final progress = <List<int>>[];
      await fake.mux(
        inputPaths: ['v.m4s', 'a.m4s'],
        outputPath: 'out.mp4',
        container: 'mp4',
        onProgress: (w, t) => progress.add([w, t]),
      );
      expect(progress, [
        [0, 100],
        [25, 100],
        [50, 100],
        [75, 100],
        [100, 100],
      ]);
      await expectLater(
        fake.mux(
          inputPaths: ['v.m4s'],
          outputPath: 'out.mp4',
          container: 'mp4',
          isCancelled: () => true,
        ),
        throwsA(
          isA<MuxException>()
              .having((e) => e.code, 'code', 'canceled')
              .having((e) => e.toString(), 'toString', contains('canceled')),
        ),
      );
      final probeResult = await fake.probe('out.mp4');
      expect(probeResult.hasVideo, isTrue);
      expect(probeResult.hasAudio, isTrue);
      expect(probeResult.videoCodecs, ['h264']);
      expect(probeResult.audioCodecs, ['aac']);
      expect(probeResult.duration, const Duration(seconds: 2));
    });

    test('MuxProbeResult defaults', () {
      const r = MuxProbeResult(hasVideo: false, hasAudio: true);
      expect(r.duration, isNull);
      expect(r.videoCodecs, isEmpty);
      expect(r.audioCodecs, isEmpty);
    });
  });
}
