/// A directory listing entry, and codecs for MLSD / LIST.
class FtpEntry {
  final String name;
  final bool isDir;
  final int size;
  final DateTime? modified;
  final DateTime? created;
  const FtpEntry(this.name, this.isDir, this.size, [this.modified, this.created]);
}

bool isHiddenName(String name) => name.startsWith('.warpftp');

String _p2(int n) => n.toString().padLeft(2, '0');

/// `YYYYMMDDHHMMSS` in UTC.
String mlsdTime(DateTime t) {
  final u = t.toUtc();
  return '${u.year.toString().padLeft(4, '0')}${_p2(u.month)}${_p2(u.day)}${_p2(u.hour)}${_p2(u.minute)}${_p2(u.second)}';
}

DateTime? parseMlsdTime(String s) {
  final m = RegExp(r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})').firstMatch(s);
  if (m == null) return null;
  return DateTime.utc(int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!),
      int.parse(m[4]!), int.parse(m[5]!), int.parse(m[6]!));
}

String formatMlsdLine(FtpEntry e, {bool mlst = false}) {
  final b = StringBuffer('type=${e.isDir ? 'dir' : 'file'};size=${e.size};');
  if (e.modified != null) b.write('modify=${mlsdTime(e.modified!)};');
  if (e.created != null) b.write('create=${mlsdTime(e.created!)};');
  b.write(' ${e.name}');
  return b.toString();
}

FtpEntry? parseMlsdLine(String line) {
  final sp = line.indexOf(' ');
  if (sp < 0) return null;
  final facts = line.substring(0, sp);
  final name = line.substring(sp + 1);
  String? type;
  int size = 0;
  DateTime? mod, cre;
  for (final f in facts.split(';')) {
    final eq = f.indexOf('=');
    if (eq < 0) continue;
    final k = f.substring(0, eq).toLowerCase(), v = f.substring(eq + 1);
    switch (k) {
      case 'type':
        type = v.toLowerCase();
      case 'size':
        size = int.tryParse(v) ?? 0;
      case 'modify':
        mod = parseMlsdTime(v);
      case 'create':
        cre = parseMlsdTime(v);
    }
  }
  if (type == null || type == 'cdir' || type == 'pdir') return null;
  if (name == '.' || name == '..' || name.isEmpty) return null;
  return FtpEntry(name, type == 'dir', size, mod, cre);
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// Unix `ls -l` style line for LIST.
String formatUnixList(FtpEntry e) {
  final t = (e.modified ?? DateTime.now()).toUtc();
  final recent = DateTime.now().toUtc().difference(t).inDays.abs() < 180;
  final date = recent
      ? '${_months[t.month - 1]} ${t.day.toString().padLeft(2)} ${_p2(t.hour)}:${_p2(t.minute)}'
      : '${_months[t.month - 1]} ${t.day.toString().padLeft(2)}  ${t.year}';
  return '${e.isDir ? 'drwxr-xr-x' : '-rw-r--r--'} 1 warp warp ${e.size.toString().padLeft(12)} $date ${e.name}';
}

/// Parses Unix and DOS style LIST lines (fallback when MLSD is not available).
FtpEntry? parseListLine(String line) {
  line = line.trimRight();
  if (line.isEmpty || line.startsWith('total')) return null;
  // DOS: 01-02-24  10:15AM  <DIR>  name   |  01-02-2024 10:15AM 1234 name
  final dos = RegExp(r'^(\d{2})-(\d{2})-(\d{2,4})\s+(\d{1,2}):(\d{2})\s*([AP]M)?\s+(<DIR>|\d+)\s+(.+)$')
      .firstMatch(line);
  if (dos != null) {
    final isDir = dos[7] == '<DIR>';
    final name = dos[8]!;
    if (name == '.' || name == '..') return null;
    return FtpEntry(name, isDir, isDir ? 0 : int.parse(dos[7]!));
  }
  final unix = RegExp(
          r'^([\-dlbcps])[rwxsStT\-]{9}[+@.]?\s+\d+\s+\S+\s+\S+\s+(\d+)\s+(\w{3}\s+\d{1,2}\s+(?:\d{4}|\d{1,2}:\d{2}))\s+(.+)$')
      .firstMatch(line);
  if (unix != null) {
    var name = unix[4]!;
    final isDir = unix[1] == 'd';
    if (unix[1] == 'l') {
      final i = name.indexOf(' -> ');
      if (i > 0) name = name.substring(0, i);
    }
    if (name == '.' || name == '..') return null;
    return FtpEntry(name, isDir, int.parse(unix[2]!));
  }
  return null;
}
