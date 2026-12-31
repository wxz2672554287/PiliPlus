import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import 'package:PiliPlus/services/mux/mux_engine.dart';
import 'package:PiliPlus/services/mux/native_mux_engine.dart';

const NativeMuxEngine _engine = NativeMuxEngine();

bool _hasNativeLibrary() {
  final env = Platform.environment['PILI_MUX_LIB'];
  if (env != null && env.isNotEmpty) {
    return File(env).existsSync();
  }
  if (Platform.isWindows) {
    return File('native/mux/build/out/windows/pili_mux.dll').existsSync();
  }
  return File('native/mux/build/out/android/arm64-v8a/libpili_mux.so').existsSync();
}

bool _hasTool(String tool) {
  try {
    final r = Process.runSync(tool, ['-version']);
    return r.exitCode == 0;
  } catch (_) {
    return false;
  }
}

final bool _skip = !(_hasNativeLibrary() && _hasTool('ffmpeg') && _hasTool('ffprobe'));
const String _skipReason =
    'native pili_mux library or ffmpeg/ffprobe missing '
    '(build native/mux/scripts/build_windows.sh on Windows first)';

late Directory _tmp;
final Map<String, String> _f = <String, String>{};

String _path(String name) => p.join(_tmp.path, name);

Future<void> _ff(List<String> args) async {
  final r = await Process.run('ffmpeg', [
    '-y',
    '-hide_banner',
    '-loglevel',
    'error',
    ...args,
  ]);
  if (r.exitCode != 0) {
    throw StateError('ffmpeg failed (${r.exitCode}): ${args.join(' ')}\n${r.stderr}');
  }
}

Future<List<Map<String, dynamic>>> _packets(String path, String stream) async {
  final r = await Process.run('ffprobe', [
    '-v',
    'error',
    '-select_streams',
    stream,
    '-show_entries',
    'packet=pts_time,dts_time,flags,data_hash',
    '-show_data_hash',
    'md5',
    '-of',
    'json',
    path,
  ]);
  if (r.exitCode != 0) {
    throw StateError('ffprobe failed: ${r.stderr}');
  }
  final map = jsonDecode(r.stdout as String) as Map<String, dynamic>;
  final list = (map['packets'] as List?) ?? const [];
  return list.cast<Map<String, dynamic>>();
}

double? _time(Map<String, dynamic> packet, String key) {
  final v = packet[key];
  if (v == null) {
    return null;
  }
  return double.tryParse(v.toString());
}

String _hashOf(Map<String, dynamic> packet) => (packet['data_hash'] as String?) ?? '';

/// Asserts stream copy: same packet count, identical packet payload hashes,
/// constant PTS/DTS shift per stream and preserved PTS-DTS deltas (B-frames).
Future<void> _expectStreamCopied(
  String input,
  String output,
  String stream, {
  String? label,
  bool checkTiming = true,
}) async {
  final a = await _packets(input, stream);
  final b = await _packets(output, stream);
  final name = label ?? stream;
  expect(a, isNotEmpty, reason: '$name input should have packets');
  expect(b.length, a.length, reason: '$name packet count');
  for (var i = 0; i < a.length; i++) {
    expect(_hashOf(b[i]), _hashOf(a[i]), reason: '$name packet $i payload hash');
  }
  if (!checkTiming) {
    return;
  }
  double? ptsShift;
  double? dtsShift;
  for (var i = 0; i < a.length; i++) {
    final inPts = _time(a[i], 'pts_time');
    final outPts = _time(b[i], 'pts_time');
    final inDts = _time(a[i], 'dts_time');
    final outDts = _time(b[i], 'dts_time');
    if (inPts != null && outPts != null) {
      final d = outPts - inPts;
      ptsShift ??= d;
      // MKV stores millisecond timestamps, so allow 1ms quantization there.
      expect(d, closeTo(ptsShift, 0.0015), reason: '$name constant PTS shift at $i');
    }
    if (inDts != null && outDts != null) {
      final d = outDts - inDts;
      dtsShift ??= d;
      expect(d, closeTo(dtsShift, 0.0015), reason: '$name constant DTS shift at $i');
    }
    if (inPts != null && inDts != null && outPts != null && outDts != null) {
      expect(
        (outPts - outDts) - (inPts - inDts),
        closeTo(0, 0.0015),
        reason: '$name PTS/DTS (B-frame reorder) preserved at $i',
      );
    }
  }
}

// ---------------------------------------------------------------------------
// Minimal ISO BMFF helpers to inject a dvcC/dvvC box into an hvc1 sample entry.

class _Box {
  _Box(this.start, this.size, this.type)
    : contentStart = start + 8,
      end = start + size;

  final int start;
  final int size;
  final String type;
  final int contentStart;
  final int end;
}

int _u32(Uint8List b, int o) =>
    (b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3];

void _writeU32(Uint8List b, int o, int v) {
  b[o] = (v >> 24) & 0xff;
  b[o + 1] = (v >> 16) & 0xff;
  b[o + 2] = (v >> 8) & 0xff;
  b[o + 3] = v & 0xff;
}

List<_Box> _parseBoxes(Uint8List b, int start, int end) {
  final boxes = <_Box>[];
  var o = start;
  while (o + 8 <= end) {
    final size = _u32(b, o);
    final type = String.fromCharCodes(b.sublist(o + 4, o + 8));
    if (size < 8 || o + size > end) {
      break;
    }
    boxes.add(_Box(o, size, type));
    o += size;
  }
  return boxes;
}

_Box _child(Uint8List b, _Box parent, String type, {int skip = 0}) {
  final children = _parseBoxes(b, parent.contentStart + skip, parent.end);
  return children.firstWhere(
    (e) => e.type == type,
    orElse: () => throw StateError('box $type not found in ${parent.type}'),
  );
}

Uint8List _injectDovi(Uint8List src, {int profile = 8}) {
  final top = _parseBoxes(src, 0, src.length);
  final moov = top.firstWhere((e) => e.type == 'moov');
  final trak = _child(src, moov, 'trak');
  final mdia = _child(src, trak, 'mdia');
  final minf = _child(src, mdia, 'minf');
  final stbl = _child(src, minf, 'stbl');
  final stsd = _child(src, stbl, 'stsd');
  final entries = _parseBoxes(src, stsd.contentStart + 8, stsd.end);
  final entry = entries.firstWhere(
    (e) => e.type == 'hvc1' || e.type == 'hev1',
    orElse: () => throw StateError('hvc1/hev1 sample entry not found'),
  );

  const boxSize = 32; // 4 size + 4 type + 24-byte DOVIDecoderConfigurationRecord
  final box = Uint8List(boxSize);
  ByteData.sublistView(box).setUint32(0, boxSize);
  final type = profile > 7 ? 'dvvC' : 'dvcC';
  box.setRange(4, 8, ascii.encode(type));
  // version 1.0, profile, level 6, rpu=1 el=0 bl=1, bl_signal_compatibility=1
  final bits = (profile << 9) | (6 << 3) | (1 << 2) | 1;
  box[8] = 1;
  box[9] = 0;
  box[10] = (bits >> 8) & 0xff;
  box[11] = bits & 0xff;
  box[12] = 0x10;

  final insertAt = entry.end;
  final out = Uint8List(src.length + boxSize);
  out
    ..setRange(0, insertAt, src)
    ..setRange(insertAt, insertAt + boxSize, box)
    ..setRange(insertAt + boxSize, out.length, src, insertAt);

  for (final b in [entry, stsd, stbl, minf, mdia, trak, moov]) {
    _writeU32(out, b.start, b.size + boxSize);
  }
  return out;
}

bool _containsBytes(Uint8List haystack, List<int> needle) {
  if (needle.isEmpty || haystack.length < needle.length) {
    return false;
  }
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    var ok = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        ok = false;
        break;
      }
    }
    if (ok) {
      return true;
    }
  }
  return false;
}

int _indexOf(Uint8List haystack, List<int> needle) {
  for (var i = 0; i <= haystack.length - needle.length; i++) {
    var ok = true;
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) {
        ok = false;
        break;
      }
    }
    if (ok) {
      return i;
    }
  }
  return -1;
}

/// Repeats a single-fragment fMP4 (moov + moof + mdat) [copies] times,
/// advancing tfdt by one period per copy so timestamps stay monotonic.
/// Used to build a large valid input for mid-run cancellation tests.
Uint8List _repeatFmp4(Uint8List src, int copies) {
  final top = _parseBoxes(src, 0, src.length);
  final moov = top.firstWhere((e) => e.type == 'moov');
  final frags = top.where((e) => e.type == 'moof' || e.type == 'mdat').toList();
  if (frags.isEmpty || frags.first.type != 'moof') {
    throw StateError('expected moof+mdat fragments');
  }
  final periodStart = frags.first.start;
  final periodEnd = frags.last.end;
  final period = Uint8List.fromList(src.sublist(periodStart, periodEnd));

  final mdhd = _indexOf(src, ascii.encode('mdhd'));
  if (mdhd < 0) {
    throw StateError('mdhd not found');
  }
  final mdhdVersion = src[mdhd + 4];
  // From the 'mdhd' type field: version/flags (+4..7) then
  // creation/modification (4+4 for v0, 8+8 for v1), then timescale.
  final timescale = _u32(src, mdhd + (mdhdVersion == 1 ? 24 : 16));
  final tfdt = _indexOf(period, ascii.encode('tfdt'));
  final mfhd = _indexOf(period, ascii.encode('mfhd'));
  if (tfdt < 0 || mfhd < 0) {
    throw StateError('tfdt/mfhd not found');
  }
  final tfdtVersion = period[tfdt + 4];
  final baseAt = tfdt + 8;
  final seqAt = mfhd + 8;
  final origBase = tfdtVersion == 1
      ? _readU64(period, baseAt)
      : _u32(period, baseAt);
  final origSeq = _u32(period, seqAt);

  final out = Uint8List(moov.end + copies * period.length)
    ..setRange(0, moov.end, src);
  var off = moov.end;
  for (var k = 0; k < copies; k++) {
    final delta = k * timescale;
    out.setRange(off, off + period.length, period);
    final base = origBase + delta;
    if (tfdtVersion == 1) {
      _writeU64(out, off + baseAt, base);
    } else {
      _writeU32(out, off + baseAt, base & 0xffffffff);
    }
    _writeU32(out, off + seqAt, origSeq + k);
    off += period.length;
  }
  return out;
}

int _readU64(Uint8List b, int o) =>
    (_u32(b, o) << 32) | _u32(b, o + 4);

void _writeU64(Uint8List b, int o, int v) {
  _writeU32(b, o, (v >> 32) & 0xffffffff);
  _writeU32(b, o + 4, v & 0xffffffff);
}

Future<void> _expectMuxFailure({
  required List<String> inputs,
  required String output,
  required String container,
  required Object code,
  bool Function()? isCancelled,
}) async {
  final outFile = File(output);
  if (outFile.existsSync()) {
    outFile.deleteSync();
  }
  await expectLater(
    _engine.mux(
      inputPaths: inputs,
      outputPath: output,
      container: container,
      isCancelled: isCancelled,
    ),
    throwsA(
      isA<MuxException>().having((e) => e.code, 'code', code),
    ),
  );
  expect(
    outFile.existsSync(),
    isFalse,
    reason: 'failed/canceled mux must not leave an output file behind',
  );
}

void main() {
  group('NativeMuxEngine fixture tests', () {
    setUpAll(() async {
      _tmp = Directory.systemTemp.createTempSync('pili_mux_test_');
      final v = _path('v_h264.m4s');
      final a = _path('a_aac.m4s');
      _f['v_h264'] = v;
      _f['a_aac'] = a;
      await _ff([
        '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=25', '-t', '2',
        '-c:v', 'libx264', '-preset', 'veryfast', '-bf', '2', '-g', '25',
        '-pix_fmt', 'yuv420p',
        '-movflags', 'frag_keyframe+empty_moov+default_base_moof',
        '-f', 'mp4', v,
      ]);
      await _ff([
        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000:duration=2',
        '-c:a', 'aac', '-b:a', '96k',
        '-movflags', 'frag_keyframe+empty_moov+default_base_moof',
        '-f', 'mp4', a,
      ]);

      final a250 = _path('a_aac_250.m4a');
      _f['a_aac_250'] = a250;
      await _ff([
        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000:duration=2',
        '-c:a', 'aac', '-b:a', '96k', '-output_ts_offset', '0.25', a250,
      ]);

      final reg = _path('v_h264_reg.mp4');
      _f['v_h264_reg'] = reg;
      await _ff([
        '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=25',
        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000:duration=2',
        '-t', '2',
        '-c:v', 'libx264', '-preset', 'veryfast', '-bf', '2', '-g', '25',
        '-pix_fmt', 'yuv420p',
        '-c:a', 'aac', '-b:a', '96k',
        '-movflags', '+faststart',
        reg,
      ]);

      final hevc = _path('v_hevc.m4s');
      _f['v_hevc'] = hevc;
      await _ff([
        '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=25', '-t', '2',
        '-c:v', 'libx265', '-preset', 'ultrafast',
        '-x265-params', 'log-level=error:bframes=2:keyint=25',
        '-pix_fmt', 'yuv420p', '-tag:v', 'hvc1',
        '-movflags', 'frag_keyframe+empty_moov+default_base_moof',
        '-f', 'mp4', hevc,
      ]);

      final av1 = _path('v_av1.m4s');
      _f['v_av1'] = av1;
      await _ff([
        '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=25', '-t', '2',
        '-c:v', 'libsvtav1', '-preset', '12', '-g', '25', '-pix_fmt', 'yuv420p',
        '-movflags', 'frag_keyframe+empty_moov+default_base_moof',
        '-f', 'mp4', av1,
      ]);

      final eac3 = _path('a_eac3.mp4');
      _f['a_eac3'] = eac3;
      await _ff([
        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000:duration=2',
        '-c:a', 'eac3', '-b:a', '192k', '-f', 'mp4', eac3,
      ]);

      final flac = _path('a_flac.flac');
      _f['a_flac'] = flac;
      await _ff([
        '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000:duration=2',
        '-c:a', 'flac', flac,
      ]);

      final base1s = _path('v_base1s.m4s');
      _f['v_base1s'] = base1s;
      await _ff([
        '-f', 'lavfi', '-i', 'testsrc2=size=640x360:rate=25', '-t', '1',
        '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '16', '-bf', '0',
        '-g', '25', '-keyint_min', '25', '-sc_threshold', '0',
        '-pix_fmt', 'yuv420p',
        '-movflags', 'frag_keyframe+empty_moov+default_base_moof',
        '-f', 'mp4', base1s,
      ]);

      final bigOffset = _path('v_h264_400k.mp4');
      _f['v_400k'] = bigOffset;
      await _ff([
        '-f', 'lavfi', '-i', 'testsrc2=size=160x90:rate=25', '-t', '1',
        '-c:v', 'libx264', '-preset', 'ultrafast', '-bf', '0',
        '-pix_fmt', 'yuv420p', '-output_ts_offset', '400000', bigOffset,
      ]);

      // HEVC + Dolby Vision configuration boxes (profile 8 -> dvvC, profile 5 -> dvcC)
      final hevcBytes = File(hevc).readAsBytesSync();
      final dv8 = _path('v_hevc_dv8.m4s');
      File(dv8).writeAsBytesSync(_injectDovi(hevcBytes, profile: 8));
      _f['v_hevc_dv8'] = dv8;
      final dv5 = _path('v_hevc_dv5.m4s');
      File(dv5).writeAsBytesSync(_injectDovi(hevcBytes, profile: 5));
      _f['v_hevc_dv5'] = dv5;
    });

    tearDownAll(() {
      if (_tmp.existsSync()) {
        _tmp.deleteSync(recursive: true);
      }
    });

    test('probe reports tracks, codecs and duration', () async {
      final v = await _engine.probe(_f['v_h264']!);
      expect(v.hasVideo, isTrue);
      expect(v.hasAudio, isFalse);
      expect(v.videoCodecs, contains('h264'));
      expect(v.audioCodecs, isEmpty);
      expect(v.duration, isNotNull);
      expect(v.duration!.inMilliseconds, closeTo(2000, 120));

      final a = await _engine.probe(_f['a_aac']!);
      expect(a.hasVideo, isFalse);
      expect(a.hasAudio, isTrue);
      expect(a.audioCodecs, contains('aac'));
      expect(a.duration!.inMilliseconds, closeTo(2021, 120));
    });

    test('H.264 + AAC -> MP4: stream copy, B-frames, progress, probe verify', () async {
      final out = _path('va_h264.mp4');
      final progress = <List<int>>[];
      await _engine.mux(
        inputPaths: [_f['v_h264']!, _f['a_aac']!],
        outputPath: out,
        container: 'mp4',
        onProgress: (w, t) => progress.add([w, t]),
      );
      final size = File(out).lengthSync();
      expect(size, greaterThan(0));
      expect(progress, isNotEmpty);
      expect(progress.last, [size, size]);

      final pr = await _engine.probe(out);
      expect(pr.hasVideo, isTrue);
      expect(pr.hasAudio, isTrue);
      expect(pr.videoCodecs, contains('h264'));
      expect(pr.audioCodecs, contains('aac'));
      expect(pr.duration!.inMilliseconds, closeTo(2080, 200));

      await _expectStreamCopied(_f['v_h264']!, out, 'v:0', label: 'h264');
      await _expectStreamCopied(_f['a_aac']!, out, 'a:0', label: 'aac');

      // B-frames: input has pts != dts, output preserves the reorder delta.
      final vp = await _packets(out, 'v:0');
      expect(vp.any((e) => _time(e, 'pts_time') != _time(e, 'dts_time')), isTrue);
    });

    test('HEVC + AAC -> MP4 and MKV', () async {
      for (final container in ['mp4', 'mkv']) {
        final out = _path('va_hevc.$container');
        await _engine.mux(
          inputPaths: [_f['v_hevc']!, _f['a_aac']!],
          outputPath: out,
          container: container,
        );
        final pr = await _engine.probe(out);
        expect(pr.hasVideo, isTrue, reason: container);
        expect(pr.hasAudio, isTrue, reason: container);
        expect(pr.videoCodecs, contains('hevc'), reason: container);
        expect(pr.audioCodecs, contains('aac'), reason: container);
        await _expectStreamCopied(_f['v_hevc']!, out, 'v:0', label: 'hevc-$container');
        await _expectStreamCopied(_f['a_aac']!, out, 'a:0', label: 'aac-$container');
      }
    });

    test('input order is type-based (audio,video) and MKV input remuxes to MP4', () async {
      final out = _path('va_h264_rev.mp4');
      await _engine.mux(
        inputPaths: [_f['a_aac']!, _f['v_h264']!],
        outputPath: out,
        container: 'mp4',
      );
      final pr = await _engine.probe(out);
      expect(pr.hasVideo, isTrue);
      expect(pr.hasAudio, isTrue);
      await _expectStreamCopied(_f['v_h264']!, out, 'v:0', label: 'rev-v');
      await _expectStreamCopied(_f['a_aac']!, out, 'a:0', label: 'rev-a');

      final mkv = _path('va_hevc.mkv');
      await _engine.mux(
        inputPaths: [_f['v_hevc']!, _f['a_aac']!],
        outputPath: mkv,
        container: 'mkv',
      );
      final fromMkv = _path('mkv_to_mp4.mp4');
      await _engine.mux(
        inputPaths: [mkv],
        outputPath: fromMkv,
        container: 'mp4',
      );
      final pr2 = await _engine.probe(fromMkv);
      expect(pr2.hasVideo, isTrue);
      expect(pr2.hasAudio, isTrue);
      expect(pr2.videoCodecs, contains('hevc'));
      expect(pr2.audioCodecs, contains('aac'));
      // Matroska only stores PTS (ms precision); the first reorder packets get
      // DTS synthesized on demux and repaired monotonically when remuxing, so
      // payloads stay bit-identical while exact reorder deltas are not kept.
      await _expectStreamCopied(
        mkv,
        fromMkv,
        'v:0',
        label: 'mkv-v',
        checkTiming: false,
      );
      await _expectStreamCopied(
        mkv,
        fromMkv,
        'a:0',
        label: 'mkv-a',
        checkTiming: false,
      );
      final outPkts = await _packets(fromMkv, 'v:0');
      var prevDts = -1e9;
      var sawReorder = false;
      for (final pkt in outPkts) {
        final pts = _time(pkt, 'pts_time')!;
        final dts = _time(pkt, 'dts_time')!;
        expect(dts, greaterThan(prevDts), reason: 'DTS must be monotonic');
        expect(pts, greaterThanOrEqualTo(dts - 0.0005), reason: 'PTS >= DTS');
        if ((pts - dts).abs() > 0.001) {
          sawReorder = true;
        }
        prevDts = dts;
      }
      expect(sawReorder, isTrue, reason: 'B-frame reorder remains visible');
    });

    test('AV1 + AAC -> MP4', () async {
      final out = _path('va_av1.mp4');
      await _engine.mux(
        inputPaths: [_f['v_av1']!, _f['a_aac']!],
        outputPath: out,
        container: 'mp4',
      );
      final pr = await _engine.probe(out);
      expect(pr.hasVideo, isTrue);
      expect(pr.hasAudio, isTrue);
      expect(pr.videoCodecs, contains('av1'));
      expect(pr.audioCodecs, contains('aac'));
      await _expectStreamCopied(_f['v_av1']!, out, 'v:0', label: 'av1');
      await _expectStreamCopied(_f['a_aac']!, out, 'a:0', label: 'aac-av1');
    });

    test('H.264 + FLAC -> MKV and FLAC-only -> MKV / FLAC', () async {
      final mkv = _path('va_flac.mkv');
      await _engine.mux(
        inputPaths: [_f['v_h264']!, _f['a_flac']!],
        outputPath: mkv,
        container: 'mkv',
      );
      final pr = await _engine.probe(mkv);
      expect(pr.hasVideo, isTrue);
      expect(pr.hasAudio, isTrue);
      expect(pr.videoCodecs, contains('h264'));
      expect(pr.audioCodecs, contains('flac'));
      await _expectStreamCopied(_f['v_h264']!, mkv, 'v:0', label: 'h264-mkv');
      await _expectStreamCopied(_f['a_flac']!, mkv, 'a:0', label: 'flac-mkv');

      final mkvOnly = _path('a_flac.mkv');
      await _engine.mux(
        inputPaths: [_f['a_flac']!],
        outputPath: mkvOnly,
        container: 'mkv',
      );
      final prMkv = await _engine.probe(mkvOnly);
      expect(prMkv.hasVideo, isFalse);
      expect(prMkv.hasAudio, isTrue);
      expect(prMkv.audioCodecs, contains('flac'));
      await _expectStreamCopied(_f['a_flac']!, mkvOnly, 'a:0', label: 'flac-only-mkv');

      final flacOnly = _path('a_out.flac');
      await _engine.mux(
        inputPaths: [_f['a_flac']!],
        outputPath: flacOnly,
        container: 'flac',
      );
      final prFlac = await _engine.probe(flacOnly);
      expect(prFlac.hasAudio, isTrue);
      expect(prFlac.hasVideo, isFalse);
      expect(prFlac.audioCodecs, contains('flac'));
      await _expectStreamCopied(_f['a_flac']!, flacOnly, 'a:0', label: 'flac-only-flac');
    });

    test('EAC3 + H.264 -> MP4', () async {
      final out = _path('va_eac3.mp4');
      await _engine.mux(
        inputPaths: [_f['v_h264']!, _f['a_eac3']!],
        outputPath: out,
        container: 'mp4',
      );
      final pr = await _engine.probe(out);
      expect(pr.hasVideo, isTrue);
      expect(pr.hasAudio, isTrue);
      expect(pr.audioCodecs, contains('eac3'));
      await _expectStreamCopied(_f['a_eac3']!, out, 'a:0', label: 'eac3');
      await _expectStreamCopied(_f['v_h264']!, out, 'v:0', label: 'h264-eac3');
    });

    test('HEVC Dolby Vision (dvcC/dvvC) preserved in MP4 with strict unofficial', () async {
      for (final key in ['v_hevc_dv8', 'v_hevc_dv5']) {
        final input = _f[key]!;
        final expectedBox = key == 'v_hevc_dv8' ? 'dvvC' : 'dvcC';
        final out = _path('$key.mp4');
        await _engine.mux(
          inputPaths: [input, _f['a_aac']!],
          outputPath: out,
          container: 'mp4',
        );
        final outBytes = File(out).readAsBytesSync();
        final typeBytes = ascii.encode(expectedBox);
        expect(
          _containsBytes(outBytes, [0, 0, 0, 32, ...typeBytes, 1, 0]),
          isTrue,
          reason: '$expectedBox box (32 bytes, version 1.0) must be written',
        );
        final inBytes = File(input).readAsBytesSync();
        final idx = _indexOf(inBytes, [0, 0, 0, 32, ...typeBytes]);
        expect(idx, greaterThanOrEqualTo(0));
        final box = inBytes.sublist(idx, idx + 32);
        expect(_containsBytes(outBytes, box), isTrue, reason: '$expectedBox record preserved');
        final pr = await _engine.probe(out);
        expect(pr.hasVideo, isTrue);
        expect(pr.videoCodecs, contains('hevc'));
        expect(pr.hasAudio, isTrue);
        await _expectStreamCopied(input, out, 'v:0', label: key);
      }
    });

    test('250ms audio start offset is preserved on shared timeline', () async {
      final out = _path('va_offset.mp4');
      await _engine.mux(
        inputPaths: [_f['v_h264']!, _f['a_aac_250']!],
        outputPath: out,
        container: 'mp4',
      );
      final inV = await _packets(_f['v_h264']!, 'v:0');
      final inA = await _packets(_f['a_aac_250']!, 'a:0');
      final outV = await _packets(out, 'v:0');
      final outA = await _packets(out, 'a:0');

      final inOffset =
          _time(inA.first, 'pts_time')! - _time(inV.first, 'pts_time')!;
      final outOffset =
          _time(outA.first, 'pts_time')! - _time(outV.first, 'pts_time')!;
      // Audio must NOT be reset to zero independently: input offset ~0.148s
      // (250ms encoder offset minus 2 B-frame reorder delay of 80ms).
      expect(inOffset, closeTo(0.148, 0.002));
      expect(outOffset, closeTo(inOffset, 0.002));
      expect(_time(outA.first, 'pts_time')!, greaterThan(0.1));
      expect(_time(outV.first, 'pts_time')!, closeTo(0, 0.001));
      expect(_time(outV.first, 'dts_time')!, lessThan(0));

      await _expectStreamCopied(_f['v_h264']!, out, 'v:0', label: 'h264-offset');
      await _expectStreamCopied(_f['a_aac_250']!, out, 'a:0', label: 'aac-offset');

      final pr = await _engine.probe(out);
      expect(pr.duration!.inMilliseconds, closeTo(2169, 250));
    });

    test('single ordinary MP4 input (video+audio) -> MP4 and MKV', () async {
      for (final container in ['mp4', 'mkv']) {
        final out = _path('reg_out.$container');
        await _engine.mux(
          inputPaths: [_f['v_h264_reg']!],
          outputPath: out,
          container: container,
        );
        final pr = await _engine.probe(out);
        expect(pr.hasVideo, isTrue, reason: container);
        expect(pr.hasAudio, isTrue, reason: container);
        await _expectStreamCopied(_f['v_h264_reg']!, out, 'v:0', label: 'reg-v-$container');
        await _expectStreamCopied(_f['v_h264_reg']!, out, 'a:0', label: 'reg-a-$container');
      }
    });

    test('single AAC audio -> M4A; FLAC in M4A is rejected explicitly', () async {
      final m4a = _path('single.m4a');
      await _engine.mux(
        inputPaths: [_f['a_aac']!],
        outputPath: m4a,
        container: 'm4a',
      );
      final pr = await _engine.probe(m4a);
      expect(pr.hasAudio, isTrue);
      expect(pr.hasVideo, isFalse);
      expect(pr.audioCodecs, contains('aac'));
      await _expectStreamCopied(_f['a_aac']!, m4a, 'a:0', label: 'm4a');

      await _expectMuxFailure(
        inputs: [_f['a_flac']!],
        output: _path('flac_bad.m4a'),
        container: 'm4a',
        code: 'unsupported_codec',
      );
    });

    test('container/codec mismatches fail cleanly without output', () async {
      await expectLater(
        _engine.mux(
          inputPaths: [_f['v_h264']!, _f['a_flac']!],
          outputPath: _path('flac_in_mp4.mp4'),
          container: 'mp4',
        ),
        throwsA(
          isA<MuxException>()
              .having((e) => e.code, 'code', 'unsupported_codec')
              .having((e) => e.message, 'message', contains('mkv')),
        ),
      );
      expect(File(_path('flac_in_mp4.mp4')).existsSync(), isFalse);

      await _expectMuxFailure(
        inputs: [_f['v_h264']!],
        output: _path('video_in_m4a.m4a'),
        container: 'm4a',
        code: 'unsupported_container',
      );
      await _expectMuxFailure(
        inputs: [_f['v_h264']!, _f['a_aac']!],
        output: _path('video_in_flac.flac'),
        container: 'flac',
        code: 'unsupported_container',
      );
      await _expectMuxFailure(
        inputs: [_f['v_h264']!],
        output: _path('unknown.avi'),
        container: 'avi',
        code: 'unsupported_container',
      );
    });

    test('single video -> MP4 has video only', () async {
      final out = _path('video_only.mp4');
      await _engine.mux(
        inputPaths: [_f['v_h264']!],
        outputPath: out,
        container: 'mp4',
      );
      final pr = await _engine.probe(out);
      expect(pr.hasVideo, isTrue);
      expect(pr.hasAudio, isFalse);
      await _expectStreamCopied(_f['v_h264']!, out, 'v:0', label: 'video-only');
    });

    test('corrupt / truncated inputs fail without pseudo-success output', () async {
      final garbage = _path('garbage.mp4');
      File(garbage).writeAsBytesSync(List<int>.generate(4096, (i) => (i * 37) & 0xff));
      await _expectMuxFailure(
        inputs: [garbage],
        output: _path('garbage_out.mp4'),
        container: 'mp4',
        code: anyOf('input_open_failed', 'no_media_stream'),
      );

      final regBytes = File(_f['v_h264_reg']!).readAsBytesSync();
      final truncated = _path('truncated.mp4');
      File(truncated).writeAsBytesSync(regBytes.sublist(0, 128));
      await _expectMuxFailure(
        inputs: [truncated],
        output: _path('truncated_out.mp4'),
        container: 'mp4',
        code: anyOf('input_open_failed', 'no_media_stream'),
      );

      // Truncated fragmented m4s: either fails cleanly (removing output) or
      // succeeds with a verified, probe-able file. Never a pseudo-success.
      final fragBytes = File(_f['v_h264']!).readAsBytesSync();
      final fragTrunc = _path('frag_trunc.m4s');
      File(fragTrunc).writeAsBytesSync(fragBytes.sublist(0, fragBytes.length ~/ 2));
      final out = _path('frag_trunc_out.mp4');
      try {
        await _engine.mux(
          inputPaths: [fragTrunc],
          outputPath: out,
          container: 'mp4',
        );
        final pr = await _engine.probe(out);
        expect(pr.hasVideo, isTrue);
        expect(pr.duration, isNotNull);
      } on MuxException catch (e) {
        expect(
          e.code,
          anyOf('input_open_failed', 'mux_failed', 'verify_failed', 'no_media_stream'),
        );
        expect(File(out).existsSync(), isFalse);
      }
    });

    test('probe rejects missing/garbage files', () async {
      await expectLater(
        _engine.probe(_path('does_not_exist.mp4')),
        throwsA(isA<MuxException>().having((e) => e.code, 'code', 'input_open_failed')),
      );
      final garbage = _path('probe_garbage.bin');
      File(garbage).writeAsBytesSync([1, 2, 3, 4, 5, 6, 7, 8]);
      await expectLater(
        _engine.probe(garbage),
        throwsA(isA<MuxException>().having((e) => e.code, 'code', 'input_open_failed')),
      );
    });

    test('unwritable output path fails with output_unwritable', () async {
      await _expectMuxFailure(
        inputs: [_f['v_h264']!, _f['a_aac']!],
        output: _path('no_such_dir${Platform.pathSeparator}out.mp4'),
        container: 'mp4',
        code: 'output_unwritable',
      );
    });

    test('timestamps beyond 4GiB of 90kHz ticks (400000s offset) stay 64-bit', () async {
      final input = _f['v_400k']!;
      final inPkts = await _packets(input, 'v:0');
      expect(_time(inPkts.first, 'dts_time')!, greaterThan(399999));
      final out = _path('offset_400k.mp4');
      await _engine.mux(
        inputPaths: [input],
        outputPath: out,
        container: 'mp4',
      );
      final outPkts = await _packets(out, 'v:0');
      expect(outPkts.length, inPkts.length);
      // Presentation starts at zero after shared-origin normalization.
      expect(_time(outPkts.first, 'pts_time')!, closeTo(0, 0.002));
      await _expectStreamCopied(input, out, 'v:0', label: '400k-offset');
      final pr = await _engine.probe(out);
      expect(pr.duration!.inMilliseconds, closeTo(1000, 150));
    });

    test('mid-run cancellation via polled isCancelled stops worker and removes output', () async {
      final baseBytes = File(_f['v_base1s']!).readAsBytesSync();
      final bigPath = _path('v_long.m4s');
      // ~95 MB of valid fMP4 fragments: enough to span multiple cancel polls.
      File(bigPath).writeAsBytesSync(_repeatFmp4(baseBytes, 300));
      final out = _path('cancel_mid.mp4');
      var calls = 0;
      final sw = Stopwatch()..start();
      try {
        await _engine.mux(
          inputPaths: [bigPath],
          outputPath: out,
          container: 'mp4',
          isCancelled: () => ++calls >= 2,
        );
        fail('expected cancellation while copying, but mux completed in '
            '${sw.elapsedMilliseconds}ms');
      } on MuxException catch (e) {
        expect(e.code, 'canceled');
      }
      expect(calls, greaterThanOrEqualTo(2));
      expect(File(out).existsSync(), isFalse,
          reason: 'canceled mux must remove partial output');
      expect(File(bigPath).existsSync(), isTrue,
          reason: 'input must never be deleted');
      File(bigPath).deleteSync();
    });

    test('cancellation rejects with canceled and removes partial output', () async {
      final out = _path('canceled.mp4');
      final inSizeV = File(_f['v_h264']!).lengthSync();
      await _expectMuxFailure(
        inputs: [_f['v_h264']!, _f['a_aac']!],
        output: out,
        container: 'mp4',
        code: 'canceled',
        isCancelled: () => true,
      );
      expect(File(_f['v_h264']!).lengthSync(), inSizeV);
      expect(File(_f['a_aac']!).existsSync(), isTrue);
    });
  }, skip: _skip ? _skipReason : false);
}
