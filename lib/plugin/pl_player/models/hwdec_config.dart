import 'package:PiliPlus/plugin/pl_player/models/hwdec_type.dart';

/// Resolved mpv hardware-decoding options used when creating a video controller.
///
/// Note: media_kit's [NativeVideoController] falls back to `'auto'` whenever
/// `hwdec` is `null`, so disabling hardware acceleration must pass an explicit
/// `'no'`. Otherwise mpv would still try hardware decoding while
/// `enableHardwareAcceleration: false` forces media_kit's software video output
/// (CPU pixel-buffer upload, resolution capped at 1920x1080).
class HwDecConfig {
  const HwDecConfig({
    required this.hwdec,
    required this.enableHardwareAcceleration,
  });

  /// Comma separated mpv `--hwdec` candidates; `'no'` when disabled.
  final String hwdec;

  /// Whether media_kit should use its hardware video output (GPU shared
  /// texture) instead of the software pixel-buffer output.
  final bool enableHardwareAcceleration;

  /// Resolves the effective options from user preferences.
  ///
  /// When [enableHA] is false the controller must run fully in software mode:
  /// mpv software decoding plus media_kit's software video output (the
  /// documented escape hatch for broken GPU drivers).
  factory HwDecConfig.resolve({
    required bool enableHA,
    required String mode,
    String? fallback,
  }) {
    if (!enableHA) {
      return const HwDecConfig(
        hwdec: 'no',
        enableHardwareAcceleration: false,
      );
    }
    var normalized = normalizeHwdecList(mode);
    if (normalized.isEmpty) {
      normalized = normalizeHwdecList(fallback ?? HwDecType.kHwdec);
    }
    if (normalized.isEmpty) {
      normalized = 'auto';
    }
    return HwDecConfig(
      hwdec: normalized,
      enableHardwareAcceleration: true,
    );
  }

  /// Trims comma separated mpv `--hwdec` candidates, dropping blanks and
  /// duplicates while preserving the user's candidate order.
  static String normalizeHwdecList(String raw) {
    final result = <String>[];
    for (final token in raw.split(',')) {
      final value = token.trim();
      if (value.isNotEmpty && !result.contains(value)) {
        result.add(value);
      }
    }
    return result.join(',');
  }

  /// mpv encoding (e.g. animated WebP conversion) only accepts copy-back
  /// hardware frames, so a trailing `auto-copy` candidate is appended.
  ///
  /// Returns null when decoding is software-only.
  static String? copyBackMode(String hwdec) {
    final normalized = normalizeHwdecList(hwdec);
    if (normalized.isEmpty || normalized == 'no') {
      return null;
    }
    final candidates = normalized.split(',');
    if (candidates.contains('auto-copy')) {
      return normalized;
    }
    return '$normalized,auto-copy';
  }
}
