/// Formatters shared by the UI and tests. Match the desktop app's text exactly.
String formatSize(num b) {
  if (b >= (1 << 30)) return '${_trim(b / (1 << 30), 2)} GB';
  if (b >= (1 << 20)) return '${_trim(b / (1 << 20), 1)} MB';
  if (b >= 1024) return '${_trim(b / 1024, 1)} KB';
  return '${b.toInt()} B';
}

String _trim(double v, int dec) {
  var s = v.toStringAsFixed(dec);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return s;
}

/// Speed in megabits per second, or kilobits per second below 1 Mb/s.
String formatSpeed(double bytesPerSec) {
  if (bytesPerSec <= 0) return '';
  final bits = bytesPerSec * 8;
  return bits >= 1e6
      ? '${(bits / 1e6).toStringAsFixed(1)} Mb/s'
      : '${(bits / 1e3).toStringAsFixed(0)} Kb/s';
}

String formatEta(double seconds) {
  final s = seconds.clamp(0, 99 * 3600).round();
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  final ss = sec.toString().padLeft(2, '0');
  if (h >= 1) return '$h:${m.toString().padLeft(2, '0')}:$ss';
  return '$m:$ss';
}

/// Exponential moving average used for speed smoothing (first 2 reports ignored by the caller).
double ema(double current, double sample) =>
    current <= 0 ? sample : current * 0.6 + sample * 0.4;

/// Per-transfer limit conversion: Mbps -> KB/s as the desktop does (Mbps*1000/8).
int mbpsToKBps(double mbps) => mbps <= 0 ? 0 : (mbps * 1000 / 8).floor().clamp(1, 1 << 30);

const _badName = r'\/:*?"<>|';
String? validateName(String n) {
  final t = n.trim();
  if (t.isEmpty) return 'Name can\'t be empty';
  for (final c in _badName.split('')) {
    if (t.contains(c)) return 'A name can\'t contain $_badName';
  }
  return null;
}
