import 'dart:io';

import 'package:PiliPlus/services/mux/android_mux_saver.dart';
import 'package:PiliPlus/services/mux/ios_mux_saver.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:PiliPlus/services/mux/windows_mux_saver.dart';
import 'package:file_picker/file_picker.dart' as picker;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Linux/macOS 桌面回退：Downloads/PiliPlus + 目录选择 + .part 原子重命名。
class DesktopMuxSaver extends DartDirectorySaver {
  DesktopMuxSaver({
    required super.platformName,
    super.defaultDescription = '下载/PiliPlus',
    super.pickDirectoryPath,
    super.diskProbe,
  }) : super(defaultDirectoryPath: _defaultDir);

  static Future<String> _defaultDir() async {
    Directory? downloads;
    try {
      downloads = await getDownloadsDirectory();
    } catch (_) {}
    final base =
        downloads?.path ??
        p.join(
          Platform.environment['HOME'] ?? Directory.current.path,
          'Downloads',
        );
    return p.join(base, 'PiliPlus');
  }
}

Future<String?> _pickDesktopDir() async {
  final uri = await picker.FilePicker.pickDirectory(dialogTitle: '选择保存位置');
  return uri?.toFilePath();
}

/// 按平台创建默认保存适配器。Android/iOS 走原生 MethodChannel，Windows/桌面走 dart:io。
MuxSaver createDefaultMuxSaver() {
  if (Platform.isAndroid) {
    return AndroidMuxSaver(bridge: MethodChannelAndroidMuxBridge());
  }
  if (Platform.isIOS) {
    return IOSMuxSaver(bridge: MethodChannelIOSMuxBridge());
  }
  if (Platform.isWindows) {
    return WindowsMuxSaver();
  }
  return DesktopMuxSaver(
    platformName: Platform.operatingSystem,
    pickDirectoryPath: _pickDesktopDir,
  );
}
