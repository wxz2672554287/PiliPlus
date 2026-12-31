import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'package:PiliPlus/services/mux/mux_engine.dart';

const int _errbufSize = 1024;

/// Maps the native pili_mux error codes to stable Dart error codes.
String _errorCodeName(int code) {
  switch (code) {
    case 1:
      return 'invalid_argument';
    case 2:
      return 'input_open_failed';
    case 3:
      return 'no_media_stream';
    case 4:
      return 'unsupported_codec';
    case 5:
      return 'unsupported_container';
    case 6:
      return 'mux_failed';
    case 7:
      return 'output_unwritable';
    case 8:
      return 'verify_failed';
    case 9:
      return 'canceled';
    case 10:
      return 'out_of_memory';
    case 11:
      return 'thread_failed';
    default:
      return 'internal_error';
  }
}

/// Throttles progress callbacks to at most one emission per [intervalMs].
///
/// Kept public and clock-injectable so the throttling logic can be unit
/// tested without spawning a native worker.
class MuxProgressThrottle {
  final int intervalMs;
  int _lastEmitMs = -1;

  MuxProgressThrottle({this.intervalMs = 200});

  bool shouldEmit(int nowMs) {
    if (_lastEmitMs < 0 || nowMs - _lastEmitMs >= intervalMs) {
      _lastEmitMs = nowMs;
      return true;
    }
    return false;
  }

  void reset() {
    _lastEmitMs = -1;
  }
}

DynamicLibrary _openLibrary() {
  final override = Platform.environment['PILI_MUX_LIB'];
  if (override != null && override.isNotEmpty) {
    try {
      return DynamicLibrary.open(override);
    } catch (e) {
      throw MuxException(
        'engine_unavailable',
        'failed to load PILI_MUX_LIB=$override: $e',
      );
    }
  }
  try {
    if (Platform.isWindows) {
      final exeDir = File(Platform.resolvedExecutable).parent.path;
      final besideExe = p.join(exeDir, 'pili_mux.dll');
      if (File(besideExe).existsSync()) {
        return DynamicLibrary.open(besideExe);
      }
      final devPath = p.join(
        Directory.current.path,
        'native',
        'mux',
        'build',
        'out',
        'windows',
        'pili_mux.dll',
      );
      if (File(devPath).existsSync()) {
        return DynamicLibrary.open(devPath);
      }
      return DynamicLibrary.open('pili_mux.dll');
    }
    if (Platform.isAndroid) {
      return DynamicLibrary.open('libpili_mux.so');
    }
    if (Platform.isIOS || Platform.isMacOS) {
      // Static library linked into the app: symbols resolve from the process.
      return DynamicLibrary.process();
    }
    if (Platform.isLinux) {
      return DynamicLibrary.open('libpili_mux.so');
    }
  } catch (e) {
    throw MuxException(
      'engine_unavailable',
      'failed to load native mux library: $e',
    );
  }
  throw const MuxException(
    'engine_unavailable',
    'native mux library is not available on this platform',
  );
}

String _readUtf8Z(Pointer<Uint8> buffer, int capacity) {
  final bytes = <int>[];
  for (var i = 0; i < capacity; i++) {
    final b = buffer[i];
    if (b == 0) {
      break;
    }
    bytes.add(b);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

String _readCString(Array<Uint8> array) {
  final bytes = <int>[];
  for (var i = 0; i < 256; i++) {
    final b = array[i];
    if (b == 0) {
      break;
    }
    bytes.add(b);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

List<String> _splitCodecs(String raw) {
  if (raw.isEmpty) {
    return const [];
  }
  return raw.split(',').where((e) => e.isNotEmpty).toList(growable: false);
}

String _normalizePath(String path) {
  final normalized = p.normalize(p.absolute(path));
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

// ---------------------------------------------------------------------------
// FFI bindings

final class _ProbeNative extends Struct {
  @Int32()
  external int hasVideo;

  @Int32()
  external int hasAudio;

  @Int64()
  external int durationUs;

  @Array(256)
  external Array<Uint8> videoCodecs;

  @Array(256)
  external Array<Uint8> audioCodecs;
}

typedef _CreateNative =
    Pointer<Void> Function(
      Pointer<Pointer<Utf8>> inputs,
      Int32 inputCount,
      Pointer<Utf8> output,
      Pointer<Utf8> container,
      Pointer<Int32> cancelFlag,
      Pointer<Utf8> errbuf,
      Int32 errbufSize,
    );
typedef _CreateDart =
    Pointer<Void> Function(
      Pointer<Pointer<Utf8>> inputs,
      int inputCount,
      Pointer<Utf8> output,
      Pointer<Utf8> container,
      Pointer<Int32> cancelFlag,
      Pointer<Utf8> errbuf,
      int errbufSize,
    );

typedef _StartNative = Int32 Function(Pointer<Void> handle);
typedef _StartDart = int Function(Pointer<Void> handle);

typedef _PollNative = Int32 Function(Pointer<Void> handle);
typedef _PollDart = int Function(Pointer<Void> handle);

typedef _GetProgressNative =
    Void Function(
      Pointer<Void> handle,
      Pointer<Int64> written,
      Pointer<Int64> total,
    );
typedef _GetProgressDart =
    void Function(
      Pointer<Void> handle,
      Pointer<Int64> written,
      Pointer<Int64> total,
    );

typedef _GetErrorNative =
    Int32 Function(Pointer<Void> handle, Pointer<Utf8> errbuf, Int32 size);
typedef _GetErrorDart =
    int Function(Pointer<Void> handle, Pointer<Utf8> errbuf, int size);

typedef _CancelNative = Void Function(Pointer<Void> handle);
typedef _CancelDart = void Function(Pointer<Void> handle);

typedef _DestroyNative = Void Function(Pointer<Void> handle);
typedef _DestroyDart = void Function(Pointer<Void> handle);

typedef _SetCancelFlagNative = Void Function(Pointer<Int32> flag, Int32 value);
typedef _SetCancelFlagDart = void Function(Pointer<Int32> flag, int value);

typedef _ProbeNativeFn =
    Int32 Function(
      Pointer<Utf8> path,
      Pointer<_ProbeNative> out,
      Pointer<Utf8> errbuf,
      Int32 errbufSize,
    );
typedef _ProbeDart =
    int Function(
      Pointer<Utf8> path,
      Pointer<_ProbeNative> out,
      Pointer<Utf8> errbuf,
      int errbufSize,
    );

typedef _VersionNative = Pointer<Utf8> Function();
typedef _VersionDart = Pointer<Utf8> Function();

final class _NativeMuxBindings {
  final DynamicLibrary _lib;

  _NativeMuxBindings(this._lib);

  late final _CreateDart create = _lib
      .lookupFunction<_CreateNative, _CreateDart>('pili_mux_create');
  late final _StartDart start = _lib
      .lookupFunction<_StartNative, _StartDart>('pili_mux_start');
  late final _PollDart poll = _lib.lookupFunction<_PollNative, _PollDart>(
    'pili_mux_poll',
  );
  late final _GetProgressDart getProgress = _lib
      .lookupFunction<_GetProgressNative, _GetProgressDart>(
        'pili_mux_get_progress',
      );
  late final _GetErrorDart getError = _lib
      .lookupFunction<_GetErrorNative, _GetErrorDart>('pili_mux_get_error');
  late final _CancelDart cancel = _lib.lookupFunction<_CancelNative, _CancelDart>(
    'pili_mux_cancel',
  );
  late final _DestroyDart destroy = _lib
      .lookupFunction<_DestroyNative, _DestroyDart>('pili_mux_destroy');
  late final _SetCancelFlagDart setCancelFlag = _lib
      .lookupFunction<_SetCancelFlagNative, _SetCancelFlagDart>(
        'pili_mux_set_cancel_flag',
      );
  late final _ProbeDart probe = _lib
      .lookupFunction<_ProbeNativeFn, _ProbeDart>('pili_mux_probe');
  late final _VersionDart version = _lib
      .lookupFunction<_VersionNative, _VersionDart>('pili_mux_version');

  /// Returns the bundled FFmpeg version string.
  String get engineVersion => version().toDartString();
}

// ---------------------------------------------------------------------------
// Worker isolate entry points (top-level so they can be sent to an isolate)

Map<String, Object?> _probeWorker(String path) {
  final pathPtr = path.toNativeUtf8();
  final errbuf = calloc<Uint8>(_errbufSize);
  final out = calloc<_ProbeNative>();
  try {
    final DynamicLibrary lib;
    try {
      lib = _openLibrary();
    } on MuxException catch (e) {
      return <String, Object?>{
        'ok': false,
        'code': e.code,
        'message': e.message,
      };
    }
    final bindings = _NativeMuxBindings(lib);
    final code = bindings.probe(
      pathPtr,
      out,
      errbuf.cast<Utf8>(),
      _errbufSize,
    );
    if (code != 0) {
      return <String, Object?>{
        'ok': false,
        'code': code,
        'message': _readUtf8Z(errbuf, _errbufSize),
      };
    }
    return <String, Object?>{
      'ok': true,
      'hasVideo': out.ref.hasVideo != 0,
      'hasAudio': out.ref.hasAudio != 0,
      'durationUs': out.ref.durationUs,
      'video': _splitCodecs(_readCString(out.ref.videoCodecs)),
      'audio': _splitCodecs(_readCString(out.ref.audioCodecs)),
    };
  } catch (e) {
    return <String, Object?>{
      'ok': false,
      'code': 'internal_error',
      'message': 'probe failed: $e',
    };
  } finally {
    calloc
      ..free(out)
      ..free(errbuf);
    malloc.free(pathPtr);
  }
}

void _muxWorkerEntry(Map<String, Object?> args) {
  final sendPort = args['sendPort']! as SendPort;
  final inputs = (args['inputs']! as List).cast<String>();
  final output = args['output']! as String;
  final container = args['container']! as String;
  final cancelAddress = args['cancelFlag']! as int;
  final cancelFlag = Pointer<Int32>.fromAddress(cancelAddress);

  final inputPtrs = calloc<Pointer<Utf8>>(inputs.length);
  final allocated = <Pointer<Utf8>>[];
  final outputPtr = output.toNativeUtf8();
  final containerPtr = container.toNativeUtf8();
  final errbuf = calloc<Uint8>(_errbufSize);
  allocated
    ..add(outputPtr)
    ..add(containerPtr);
  for (var i = 0; i < inputs.length; i++) {
    final ptr = inputs[i].toNativeUtf8();
    allocated.add(ptr);
    inputPtrs[i] = ptr;
  }

  _NativeMuxBindings? bindings;
  Pointer<Void> handle = nullptr;
  var buffersFreed = false;

  void freeBuffers() {
    if (buffersFreed) {
      return;
    }
    buffersFreed = true;
    for (final ptr in allocated) {
      malloc.free(ptr);
    }
    calloc
      ..free(inputPtrs)
      ..free(errbuf);
  }

  void finish(
    int status,
    Object code,
    String message,
    int written,
    int total,
  ) {
    sendPort.send(<String, Object?>{
      'type': 'done',
      'status': status,
      'code': code,
      'message': message,
      'written': written,
      'total': total,
    });
    freeBuffers();
  }

  try {
    bindings = _NativeMuxBindings(_openLibrary());
    handle = bindings.create(
      inputPtrs,
      inputs.length,
      outputPtr,
      containerPtr,
      cancelFlag,
      errbuf.cast<Utf8>(),
      _errbufSize,
    );
    if (handle == nullptr) {
      final msg = _readUtf8Z(errbuf, _errbufSize);
      finish(2, 'out_of_memory', msg.isEmpty ? 'failed to create mux job' : msg, 0, 0);
      return;
    }
    final startCode = bindings.start(handle);
    if (startCode != 0) {
      final code = bindings.getError(handle, errbuf.cast<Utf8>(), _errbufSize);
      final msg = _readUtf8Z(errbuf, _errbufSize);
      bindings.destroy(handle);
      handle = nullptr;
      finish(2, code != 0 ? code : startCode, msg, 0, 0);
      return;
    }

    final writtenPtr = calloc<Int64>();
    final totalPtr = calloc<Int64>();
    var lastWritten = -1;
    var lastTotal = -1;
    Timer? timer;
    timer = Timer.periodic(const Duration(milliseconds: 60), (_) {
      final activeBindings = bindings;
      if (activeBindings == null || handle == nullptr) {
        timer?.cancel();
        return;
      }
      final status = activeBindings.poll(handle);
      activeBindings.getProgress(handle, writtenPtr, totalPtr);
      final written = writtenPtr.value;
      final total = totalPtr.value;
      if (status == 0) {
        if (written != lastWritten || total != lastTotal) {
          lastWritten = written;
          lastTotal = total;
          sendPort.send(<String, Object?>{
            'type': 'progress',
            'written': written,
            'total': total,
          });
        }
        return;
      }
      timer?.cancel();
      final code = activeBindings.getError(
        handle,
        errbuf.cast<Utf8>(),
        _errbufSize,
      );
      final msg = _readUtf8Z(errbuf, _errbufSize);
      activeBindings.destroy(handle);
      handle = nullptr;
      calloc
        ..free(writtenPtr)
        ..free(totalPtr);
      finish(status, code, msg, written, total);
    });
  } catch (e) {
    if (handle != nullptr && bindings != null) {
      try {
        bindings.destroy(handle);
      } catch (_) {
        // Ignore cleanup failures while reporting the original error.
      }
      handle = nullptr;
    }
    if (e is MuxException) {
      finish(2, e.code, e.message, 0, 0);
    } else {
      finish(2, 'internal_error', 'native mux worker error: $e', 0, 0);
    }
  }
}

// ---------------------------------------------------------------------------
// Public engine

/// Application wiring hook for `muxEngineFactory`:
/// `muxEngineFactory = createNativeMuxEngine;`.
MuxEngine createNativeMuxEngine() => const NativeMuxEngine();

/// FFI-backed [MuxEngine] using the bundled pili_mux native library.
///
/// All work runs in a dedicated isolate; cancellation is polled in Dart and
/// propagated through an atomic 32-bit flag shared with the native worker.
class NativeMuxEngine implements MuxEngine {
  const NativeMuxEngine();

  @override
  Future<void> mux({
    required List<String> inputPaths,
    required String outputPath,
    required String container,
    void Function(int writtenBytes, int totalBytes)? onProgress,
    bool Function()? isCancelled,
  }) async {
    if (inputPaths.isEmpty) {
      throw const MuxException('invalid_argument', 'inputPaths must not be empty');
    }
    for (final input in inputPaths) {
      if (input.trim().isEmpty) {
        throw const MuxException('invalid_argument', 'inputPaths contains an empty path');
      }
      if (_normalizePath(input) == _normalizePath(outputPath)) {
        throw const MuxException(
          'invalid_argument',
          'outputPath must not equal an input path',
        );
      }
    }
    if (outputPath.trim().isEmpty) {
      throw const MuxException('invalid_argument', 'outputPath must not be empty');
    }
    if (container.trim().isEmpty) {
      throw const MuxException('invalid_argument', 'container must not be empty');
    }

    final cancelFlag = calloc<Int32>()..value = 0;
    final receivePort = ReceivePort();
    final completer = Completer<void>();
    final throttle = MuxProgressThrottle();
    final watch = Stopwatch()..start();
    Timer? cancelTimer;
    StreamSubscription<dynamic>? subscription;
    var finished = false;

    void cleanup() {
      cancelTimer?.cancel();
      cancelTimer = null;
      subscription?.cancel();
      subscription = null;
      receivePort.close();
      calloc.free(cancelFlag);
    }

    subscription = receivePort.listen((dynamic message) {
      if (finished) {
        return;
      }
      if (message is List && message.length >= 2) {
        // Uncaught error forwarded from the worker isolate (onError port).
        finished = true;
        cleanup();
        if (!completer.isCompleted) {
          completer.completeError(
            MuxException('internal_error', 'mux worker crashed: ${message[0]}'),
          );
        }
        return;
      }
      if (message is! Map) {
        return;
      }
      final type = message['type'];
      if (type == 'progress') {
        final written = (message['written']! as num).toInt();
        final total = (message['total']! as num).toInt();
        if (throttle.shouldEmit(watch.elapsedMilliseconds)) {
          onProgress?.call(written, total);
        }
        return;
      }
      if (type != 'done') {
        return;
      }
      finished = true;
      final status = (message['status']! as num).toInt();
      final written = (message['written']! as num).toInt();
      final total = (message['total']! as num).toInt();
      final rawCode = message['code'];
      final msg = (message['message'] as String?) ?? '';
      if (status == 1) {
        onProgress?.call(written, total);
        cleanup();
        if (!completer.isCompleted) {
          completer.complete();
        }
      } else {
        cleanup();
        final String codeName;
        if (rawCode is String) {
          codeName = rawCode;
        } else if (rawCode is num) {
          codeName = _errorCodeName(rawCode.toInt());
        } else {
          codeName = 'internal_error';
        }
        if (!completer.isCompleted) {
          completer.completeError(
            MuxException(codeName, msg.isEmpty ? codeName : msg),
          );
        }
      }
    });

    try {
      final bindings = _NativeMuxBindings(_openLibrary());
      if (isCancelled != null) {
        void pollCancel() {
          bool cancelled = false;
          try {
            cancelled = isCancelled();
          } catch (_) {
            cancelled = false;
          }
          if (cancelled) {
            bindings.setCancelFlag(cancelFlag, 1);
          }
        }

        pollCancel();
        cancelTimer = Timer.periodic(
          const Duration(milliseconds: 80),
          (_) => pollCancel(),
        );
      }
      await Isolate.spawn(
        _muxWorkerEntry,
        <String, Object?>{
          'sendPort': receivePort.sendPort,
          'inputs': inputPaths,
          'output': outputPath,
          'container': container,
          'cancelFlag': cancelFlag.address,
        },
        onError: receivePort.sendPort,
        errorsAreFatal: true,
      );
    } catch (e) {
      if (!finished) {
        finished = true;
        cleanup();
        if (e is MuxException) {
          rethrow;
        }
        throw MuxException(
          'engine_unavailable',
          'failed to start mux worker: $e',
        );
      }
    }
    return completer.future;
  }

  @override
  Future<MuxProbeResult> probe(String path) async {
    if (path.trim().isEmpty) {
      throw const MuxException('invalid_argument', 'path must not be empty');
    }
    final Map<String, Object?> result;
    try {
      result = await Isolate.run(() => _probeWorker(path));
    } catch (e) {
      throw MuxException('internal_error', 'probe failed: $e');
    }
    if (result['ok'] != true) {
      final rawCode = result['code'];
      final String codeName;
      if (rawCode is String) {
        codeName = rawCode;
      } else if (rawCode is num) {
        codeName = _errorCodeName(rawCode.toInt());
      } else {
        codeName = 'internal_error';
      }
      final message = (result['message'] as String?) ?? codeName;
      throw MuxException(codeName, message.isEmpty ? codeName : message);
    }
    final durationUs = (result['durationUs'] as num?)?.toInt() ?? -1;
    final video = ((result['video'] as List?) ?? const []).cast<String>();
    final audio = ((result['audio'] as List?) ?? const []).cast<String>();
    return MuxProbeResult(
      hasVideo: result['hasVideo'] == true,
      hasAudio: result['hasAudio'] == true,
      duration: durationUs > 0 ? Duration(microseconds: durationUs) : null,
      videoCodecs: video,
      audioCodecs: audio,
    );
  }
}
