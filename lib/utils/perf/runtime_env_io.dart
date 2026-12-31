import 'dart:io';

/// 读取进程级环境变量；桌面 release 可直接用 `PILIPLUS_*=1` 启动做 A/B。
String? readRuntimeEnv(String name) {
  try {
    return Platform.environment[name];
  } catch (_) {
    return null;
  }
}

/// 追加一行性能日志；失败静默，不能影响 UI。
void appendRuntimeLog(String path, String line) {
  try {
    final file = File(path);
    file.parent.createSync(recursive: true);
    file.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
  } catch (_) {}
}
