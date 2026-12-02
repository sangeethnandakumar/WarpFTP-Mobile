import 'package:flutter/foundation.dart';

enum LogLevel { info, warn, error }

class LogEntry {
  final DateTime time;
  final LogLevel level;
  final String tag;
  final String message;
  final String? stack;
  LogEntry(this.time, this.level, this.tag, this.message, this.stack);

  String get timeText {
    String t(int n, [int w = 2]) => n.toString().padLeft(w, '0');
    return '${t(time.hour)}:${t(time.minute)}:${t(time.second)}.${t(time.millisecond, 3)}';
  }

  @override
  String toString() {
    final b = StringBuffer('[$timeText] ${level.name.toUpperCase()} $tag: $message');
    if (stack != null && stack!.trim().isNotEmpty) b.write('\n$stack');
    return b.toString();
  }
}

/// In-memory app log (testing stage): every error, failure and notable event ends up here
/// so it can be copied from the Logs tab. Works from the UI isolate; other isolates forward to it.
class AppLog extends ChangeNotifier {
  static const _max = 3000;
  final List<LogEntry> entries = [];

  void add(LogLevel level, String tag, String message, [Object? stack]) {
    entries.add(LogEntry(DateTime.now(), level, tag, message, stack?.toString()));
    if (entries.length > _max) entries.removeRange(0, entries.length - _max);
    debugPrint('[$tag] ${level.name}: $message');
    notifyListeners();
  }

  void info(String tag, String message) => add(LogLevel.info, tag, message);
  void warn(String tag, String message, [Object? stack]) => add(LogLevel.warn, tag, message, stack);

  /// Logs an exception with its call stack.
  void error(String tag, Object error, [StackTrace? stack, String? context]) =>
      add(LogLevel.error, tag, '${context == null ? '' : '$context: '}${error.runtimeType}: $error', stack ?? StackTrace.current);

  void clear() {
    entries.clear();
    notifyListeners();
  }

  String export({bool errorsOnly = false}) => entries
      .where((e) => !errorsOnly || e.level != LogLevel.info)
      .map((e) => e.toString())
      .join('\n\n');
}

/// Global instance: reachable from services without threading it through every constructor.
final appLog = AppLog();
