import 'dart:io';

import 'package:PiliPlus/services/mux/mux_disk.dart';
import 'package:PiliPlus/services/mux/mux_saver.dart';
import 'package:file_picker/file_picker.dart' as picker;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Windows：默认 下载/PiliPlus，file_picker 目录选择 + dart:io 写 .part 后原子 rename。
class WindowsMuxSaver extends DartDirectorySaver {
  WindowsMuxSaver({
    DiskSpaceProbe? diskProbe,
    Future<String?> Function()? pickDirectoryPath,
  }) : super(
         platformName: 'windows',
         defaultDirectoryPath: _defaultDir,
         defaultDescription: '下载/PiliPlus',
         pickDirectoryPath: pickDirectoryPath ?? _pickDir,
         diskProbe: diskProbe ?? const PlatformDiskSpaceProbe(),
       );

  static Future<String> _defaultDir() async {
    Directory? downloads;
    try {
      downloads = await getDownloadsDirectory();
    } catch (_) {}
    final base =
        downloads?.path ??
        p.join(
          Platform.environment['USERPROFILE'] ??
              Platform.environment['HOME'] ??
              Directory.current.path,
          'Downloads',
        );
    return p.join(base, 'PiliPlus');
  }

  static Future<String?> _pickDir() async {
    final uri = await picker.FilePicker.pickDirectory(
      dialogTitle: '选择保存位置',
    );
    if (uri == null) return null;
    return uri.toFilePath();
  }
}
