import 'package:PiliPlus/models_new/download/bili_download_entry_info.dart';

/// 保存文件名清洗与重名编号。
abstract final class MuxNaming {
  static const int maxBaseLength = 120;

  static final RegExp _illegal = RegExp(r'[<>:"/\\|?*\x00-\x1F]');
  static final RegExp _whitespace = RegExp(r'\s+');

  static const Set<String> _reservedNames = {
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
  };

  /// 是否为 Windows 保留设备名（不区分大小写，带扩展名也算，如 CON.txt）。
  static bool isWindowsReserved(String name) {
    final base = name.split('.').first.trim().toUpperCase();
    return _reservedNames.contains(base);
  }

  /// 清洗非法字符、Windows 保留名、尾部点/空格、超长与空标题。
  static String sanitize(String raw, {required String fallback}) {
    var text = raw.replaceAll(_illegal, '_').replaceAll(_whitespace, ' ').trim();
    text = _trimDotsAndSpaces(text);
    if (text.isEmpty || text == '.' || text == '..') {
      text = _trimDotsAndSpaces(fallback.replaceAll(_illegal, '_'));
    }
    if (text.isEmpty) {
      text = 'video';
    }
    // 按 Unicode 码点截断，避免截断代理对。
    final runes = text.runes.toList();
    if (runes.length > maxBaseLength) {
      text = String.fromCharCodes(runes.take(maxBaseLength)).trim();
      text = _trimDotsAndSpaces(text);
      if (text.isEmpty) text = 'video';
    }
    if (isWindowsReserved(text)) {
      text = '_$text';
    }
    return text;
  }

  static String _trimDotsAndSpaces(String value) {
    var end = value.length;
    while (end > 0) {
      final ch = value.codeUnitAt(end - 1);
      if (ch == 0x20 || ch == 0x2E) {
        end--;
      } else {
        break;
      }
    }
    return value.substring(0, end);
  }

  /// 由缓存条目生成基础文件名（不含扩展名）。
  static String buildBaseName(BiliDownloadEntryInfo entry) {
    final show = entry.showTitle.trim();
    final title = entry.title.trim();
    String raw;
    if (title.isNotEmpty && show.isNotEmpty && title != show) {
      raw = '$title - $show';
    } else if (show.isNotEmpty) {
      raw = show;
    } else {
      raw = title;
    }
    final avid = entry.avid;
    final cid = entry.pageData?.cid ?? entry.source?.cid ?? 0;
    final fallback = avid > 0 ? 'avid_$avid' : 'cid_$cid';
    return sanitize(raw, fallback: fallback);
  }

  static String withExtension(String base, String container) =>
      '$base.${container.startsWith('.') ? container.substring(1) : container}';

  /// 在 [exists] 返回 true 时依次尝试 名称 (2).ext、名称 (3).ext…
  static String uniqueFileName({
    required String base,
    required String ext,
    required bool Function(String fileName) exists,
  }) {
    final first = withExtension(base, ext);
    if (!exists(first)) return first;
    for (var index = 2; index < 100000; index++) {
      final candidate = withExtension('$base ($index)', ext);
      if (!exists(candidate)) return candidate;
    }
    return withExtension('$base (${DateTime.now().millisecondsSinceEpoch})', ext);
  }

  /// 简单校验：文件名不会导致路径穿越。
  static bool isSafeFileName(String name) =>
      name.isNotEmpty &&
      name != '.' &&
      name != '..' &&
      !name.contains('/') &&
      !name.contains('\\') &&
      !name.contains('\x00');
}
