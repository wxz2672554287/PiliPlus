import 'package:PiliPlus/plugin/pl_player/models/hwdec_config.dart';
import 'package:PiliPlus/plugin/pl_player/models/hwdec_type.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HwDecConfig.resolve', () {
    test('disabled forces software decoding and software video output', () {
      final config = HwDecConfig.resolve(
        enableHA: false,
        mode: 'd3d11va,auto-safe',
      );
      expect(config.hwdec, 'no');
      expect(config.enableHardwareAcceleration, isFalse);
    });

    test('disabled ignores empty mode and stays explicit no', () {
      final config = HwDecConfig.resolve(enableHA: false, mode: '');
      expect(config.hwdec, 'no');
      expect(config.enableHardwareAcceleration, isFalse);
    });

    test('enabled keeps configured candidate order and trims blanks', () {
      final config = HwDecConfig.resolve(
        enableHA: true,
        mode: ' d3d11va , auto-safe ,, d3d11va ',
      );
      expect(config.hwdec, 'd3d11va,auto-safe');
      expect(config.enableHardwareAcceleration, isTrue);
    });

    test('enabled with empty mode falls back to platform default', () {
      final config = HwDecConfig.resolve(
        enableHA: true,
        mode: ' , ',
      );
      expect(config.hwdec, HwDecType.kHwdec);
      expect(config.enableHardwareAcceleration, isTrue);
    });

    test('enabled with custom fallback uses fallback when mode is blank', () {
      final config = HwDecConfig.resolve(
        enableHA: true,
        mode: '',
        fallback: 'auto-safe',
      );
      expect(config.hwdec, 'auto-safe');
      expect(config.enableHardwareAcceleration, isTrue);
    });

    test('explicit software mode keeps hardware video output when enabled', () {
      final config = HwDecConfig.resolve(enableHA: true, mode: 'no');
      expect(config.hwdec, 'no');
      expect(config.enableHardwareAcceleration, isTrue);
    });
  });

  group('HwDecConfig.copyBackMode', () {
    test('returns null for software-only decoding', () {
      expect(HwDecConfig.copyBackMode('no'), isNull);
      expect(HwDecConfig.copyBackMode(' , '), isNull);
    });

    test('appends auto-copy for direct hardware candidates', () {
      expect(HwDecConfig.copyBackMode('auto'), 'auto,auto-copy');
      expect(
        HwDecConfig.copyBackMode('d3d11va,auto-safe'),
        'd3d11va,auto-safe,auto-copy',
      );
    });

    test('does not duplicate an existing auto-copy candidate', () {
      expect(HwDecConfig.copyBackMode('auto-copy'), 'auto-copy');
      expect(
        HwDecConfig.copyBackMode('d3d11va,auto-copy'),
        'd3d11va,auto-copy',
      );
    });
  });
}
