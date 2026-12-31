/// Web/non-IO 平台无法读取进程环境变量，统一返回 null。
String? readRuntimeEnv(String name) => null;

/// Web/non-IO 平台不落盘性能日志。
void appendRuntimeLog(String path, String line) {}
