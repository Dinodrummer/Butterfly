import 'dart:io';

int _logLines = 0;
File? _logFile;

void logPinchEvent(String line, {bool flush = false}) {
  if (!Platform.isWindows || _logLines >= 1200) return;
  try {
    final file = _logFile ??= File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}butterfly_pinch.log',
    );
    if (_logLines == 0) {
      file.writeAsStringSync('');
    }
    _logLines++;
    file.writeAsStringSync(
      '${DateTime.now().toIso8601String()} $line\n',
      mode: FileMode.append,
      flush: flush,
    );
  } catch (_) {}
}
