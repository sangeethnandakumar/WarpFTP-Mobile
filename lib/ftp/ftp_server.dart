import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'entry.dart';
import 'limiter.dart';

/// Event for the app layer (third-party transfer observation).
class FtpServerEvent {
  final String kind; // begin | end
  final String id;
  final String cmd; // RETR | STOR | APPE
  final String path; // ftp path
  final String remoteIp;
  final bool ok;
  const FtpServerEvent(this.kind, this.id, this.cmd, this.path, this.remoteIp, this.ok);
}

/// Plain-FTP server: single account, jailed to [root]. Pure dart:io so it can run in its own isolate.
class FtpServer {
  final String root;
  final String user;
  final String password;
  final String lanIp;
  final int pasvMin, pasvMax;
  final void Function(FtpServerEvent)? onEvent;
  /// level: info | warn | error
  final void Function(String level, String message, [String? stack])? onLog;
  final int maxConnections;
  final Duration idleTimeout;

  ServerSocket? _server;
  final Set<_Session> _sessions = {};
  int _idSeq = 0;

  FtpServer({
    required this.root,
    required this.user,
    required this.password,
    required this.lanIp,
    this.pasvMin = 0,
    this.pasvMax = 0,
    this.onEvent,
    this.onLog,
    this.maxConnections = 64,
    this.idleTimeout = const Duration(minutes: 10),
  });

  int get port => _server?.port ?? 0;

  Future<int> start(int port) async {
    await Directory(root).create(recursive: true); // the share must exist before anyone connects
    _server = await ServerSocket.bind(InternetAddress.anyIPv4, port, shared: false);
    _server!.listen(_accept, onError: (_) {});
    return _server!.port;
  }

  Future<void> stop() async {
    try {
      await _server?.close();
    } catch (_) {}
    _server = null;
    for (final s in _sessions.toList()) {
      s.close();
    }
    _sessions.clear();
  }

  void _accept(Socket c) {
    if (_sessions.length >= maxConnections) {
      c.write('421 Too many connections\r\n');
      c.destroy();
      return;
    }
    tuneSocket(c, buffer: 64 << 10);
    final s = _Session(this, c);
    _sessions.add(s);
    s.run().whenComplete(() => _sessions.remove(s));
  }

  /// Maps an FTP path to a local path inside [root], or null when it escapes the jail.
  String? resolve(String cwd, String arg) {
    final parts = <String>[];
    final raw = arg.startsWith('/') ? arg : '$cwd/$arg';
    for (final seg in raw.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isEmpty) continue; // stay inside the jail
        parts.removeLast();
      } else {
        if (seg.contains('\u0000') || (Platform.isWindows && seg.contains(RegExp(r'[<>:"|?*\\]')))) return null;
        parts.add(seg);
      }
    }
    final r = root.endsWith(Platform.pathSeparator) ? root.substring(0, root.length - 1) : root;
    return parts.isEmpty ? r : '$r${Platform.pathSeparator}${parts.join(Platform.pathSeparator)}';
  }

  String ftpPathOf(String cwd, String arg) {
    final parts = <String>[];
    final raw = arg.startsWith('/') ? arg : '$cwd/$arg';
    for (final seg in raw.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (parts.isNotEmpty) parts.removeLast();
      } else {
        parts.add(seg);
      }
    }
    return '/${parts.join('/')}';
  }

  String nextId() => '${++_idSeq}';
}


class _Session {
  final FtpServer srv;
  final Socket ctrl;
  String cwd = '/';
  bool authed = false;
  String? pendingUser;
  int rest = 0;
  String? renameFrom;
  String type = 'I';
  ServerSocket? _pasv;
  Completer<Socket>? _pasvConn;
  InternetAddress? _activeHost;
  int _activePort = 0;
  Socket? _activeData;
  bool _closed = false;
  Timer? _idle;
  final _queue = StreamController<String>();
  final String remoteIp;

  _Session(this.srv, this.ctrl) : remoteIp = _ip4(ctrl.remoteAddress);

  static String _ip4(InternetAddress a) {
    final s = a.address;
    return s.startsWith('::ffff:') ? s.substring(7) : s;
  }

  void _reply(String s) {
    if (_closed) return;
    try {
      ctrl.add(utf8.encode('$s\r\n'));
    } catch (_) {}
  }

  void _multi(int code, String head, List<String> lines, String tail) {
    final b = StringBuffer('$code-$head\r\n');
    for (final l in lines) {
      b.write(' $l\r\n');
    }
    b.write('$code $tail');
    _reply(b.toString());
  }

  void _resetIdle() {
    _idle?.cancel();
    _idle = Timer(srv.idleTimeout, () {
      _reply('421 Idle timeout');
      close();
    });
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _idle?.cancel();
    _closeData();
    try {
      ctrl.destroy();
    } catch (_) {}
    if (!_queue.isClosed) _queue.close();
  }

  Future<void> run() async {
    _reply('220 WarpFTP ready');
    _resetIdle();
    final done = Completer<void>();
    ctrl
        .cast<List<int>>()
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen((line) {
      _resetIdle();
      final up = line.trimLeft().toUpperCase();
      if (_transferActive && (up == 'ABOR' || up.startsWith('ABOR '))) {
        _abortRequested = true;
        _closeData();
        return;
      }
      if (!_queue.isClosed) _queue.add(line);
    }, onDone: () {
      if (!done.isCompleted) done.complete();
      close();
    }, onError: (_) {
      if (!done.isCompleted) done.complete();
      close();
    }, cancelOnError: true);

    await for (final line in _queue.stream) {
      try {
        await _handle(line);
      } catch (e, st) {
        srv.onLog?.call('error', 'FTP command failed ($line) from $remoteIp: $e', st.toString());
        _reply('451 Local error: ${e.toString().split('\n').first}');
      }
      if (_closed) break;
    }
    close();
  }

  String _lastListError = '';
  bool _transferActive = false;
  bool _abortRequested = false;

  Future<void> _handle(String line) async {
    final sp = line.indexOf(' ');
    final cmd = (sp < 0 ? line : line.substring(0, sp)).trim().toUpperCase();
    final arg = sp < 0 ? '' : line.substring(sp + 1);
    if (cmd.isEmpty) return;

    switch (cmd) {
      case 'USER':
        pendingUser = arg;
        authed = false;
        _reply('331 Password required');
        return;
      case 'PASS':
        if (pendingUser == srv.user && arg == srv.password) {
          authed = true;
          _reply('230 Logged in');
        } else {
          authed = false;
          srv.onLog?.call('warn', 'FTP login rejected from $remoteIp (user "$pendingUser")');
          _reply('530 Login incorrect');
        }
        return;
      case 'QUIT':
        _reply('221 Goodbye');
        await ctrl.flush().catchError((_) {});
        close();
        return;
      case 'NOOP':
        _reply('200 OK');
        return;
      case 'SYST':
        _reply('215 UNIX Type: L8');
        return;
      case 'FEAT':
        _reply('211-Features:\r\n MLST type*;size*;modify*;create*;\r\n MLSD\r\n REST STREAM\r\n SIZE\r\n MDTM\r\n MFMT\r\n UTF8\r\n EPSV\r\n TVFS\r\n211 End');
        return;
      case 'OPTS':
        final o = arg.toUpperCase();
        if (o.startsWith('UTF8')) {
          _reply('200 UTF8 is on');
        } else if (o.startsWith('MLST')) {
          _reply('200 MLST OPTS type;size;modify;create;');
        } else {
          _reply('501 Option not understood');
        }
        return;
      case 'AUTH':
        _reply('502 TLS not supported');
        return;
      case 'PBSZ':
      case 'PROT':
        _reply('503 TLS not supported');
        return;
      case 'HELP':
        _reply('214 WarpFTP');
        return;
    }

    if (!authed) {
      _reply('530 Please login with USER and PASS');
      return;
    }

    switch (cmd) {
      case 'PWD':
      case 'XPWD':
        _reply('257 "${cwd.replaceAll('"', '""')}" is the current directory');
      case 'CWD':
      case 'XCWD':
        final p = srv.resolve(cwd, arg);
        if (p != null && await Directory(p).exists()) {
          cwd = srv.ftpPathOf(cwd, arg);
          _reply('250 Directory changed');
        } else {
          _reply('550 No such directory');
        }
      case 'CDUP':
      case 'XCUP':
        cwd = srv.ftpPathOf(cwd, '..');
        _reply('250 Directory changed');
      case 'TYPE':
        final t = arg.trim().toUpperCase();
        if (t.startsWith('I') || t.startsWith('L')) {
          type = 'I';
          _reply('200 Type set to I');
        } else if (t.startsWith('A')) {
          type = 'A';
          _reply('200 Type set to A');
        } else {
          _reply('504 Unsupported type');
        }
      case 'MODE':
        _reply(arg.toUpperCase() == 'S' ? '200 Mode set to S' : '504 Only stream mode');
      case 'STRU':
        _reply(arg.toUpperCase() == 'F' ? '200 Structure set to F' : '504 Only file structure');
      case 'PASV':
        await _pasvStart(false);
      case 'EPSV':
        if (arg.toUpperCase() == 'ALL') {
          _reply('200 OK');
        } else {
          await _pasvStart(true);
        }
      case 'PORT':
        _port(arg);
      case 'EPRT':
        _eprt(arg);
      case 'LIST':
      case 'NLST':
      case 'MLSD':
        await _list(cmd, arg);
      case 'MLST':
        await _mlst(arg);
      case 'STAT':
        if (arg.trim().isEmpty) {
          _multi(211, 'WarpFTP status', ['Logged in as ${srv.user}', 'TYPE: $type'], 'End of status');
        } else {
          await _statList(arg);
        }
      case 'RETR':
        await _retr(arg);
      case 'STOR':
        await _stor(arg, append: false);
      case 'APPE':
        await _stor(arg, append: true);
      case 'REST':
        final n = int.tryParse(arg.trim());
        if (n == null || n < 0) {
          _reply('501 Bad offset');
        } else {
          rest = n;
          _reply('350 Restarting at $n');
        }
      case 'SIZE':
        final p = srv.resolve(cwd, arg);
        if (p != null && await FileSystemEntity.isFile(p)) {
          _reply('213 ${await File(p).length()}');
        } else {
          _reply('550 File not found');
        }
      case 'MDTM':
        final p = srv.resolve(cwd, arg);
        if (p != null && await FileSystemEntity.type(p) != FileSystemEntityType.notFound) {
          _reply('213 ${mlsdTime((await File(p).stat()).modified)}');
        } else {
          _reply('550 File not found');
        }
      case 'MFMT':
        final i = arg.indexOf(' ');
        if (i < 0) {
          _reply('501 Syntax');
        } else {
          final t = parseMlsdTime(arg.substring(0, i));
          final p = srv.resolve(cwd, arg.substring(i + 1));
          if (t == null || p == null || !await File(p).exists()) {
            _reply('550 Failed');
          } else {
            try {
              await File(p).setLastModified(t);
              _reply('213 Modify=${mlsdTime(t)}; ${arg.substring(i + 1)}');
            } catch (_) {
              _reply('550 Failed');
            }
          }
        }
      case 'MKD':
      case 'XMKD':
        final p = srv.resolve(cwd, arg);
        if (p == null) {
          _reply('550 Invalid path');
        } else {
          try {
            await Directory(p).create(recursive: true);
            _reply('257 "${srv.ftpPathOf(cwd, arg)}" created');
          } catch (e, st) {
            srv.onLog?.call('error', 'MKD cannot create $p: ${_why(e)}', st.toString());
            _reply('550 Cannot create directory: ${_why(e)} [$p]');
          }
        }
      case 'RMD':
      case 'XRMD':
        final p = srv.resolve(cwd, arg);
        if (p == null || p == srv.root) {
          _reply('550 Invalid path');
        } else {
          try {
            await Directory(p).delete();
            _reply('250 Directory removed');
          } catch (_) {
            _reply('550 Cannot remove directory (not empty?)');
          }
        }
      case 'DELE':
        final p = srv.resolve(cwd, arg);
        if (p == null) {
          _reply('550 Invalid path');
        } else {
          try {
            await File(p).delete();
            _reply('250 Deleted');
          } catch (_) {
            _reply('550 Cannot delete');
          }
        }
      case 'RNFR':
        final p = srv.resolve(cwd, arg);
        if (p != null && await FileSystemEntity.type(p) != FileSystemEntityType.notFound) {
          renameFrom = p;
          _reply('350 Ready for RNTO');
        } else {
          renameFrom = null;
          _reply('550 File not found');
        }
      case 'RNTO':
        final from = renameFrom;
        renameFrom = null;
        final to = srv.resolve(cwd, arg);
        if (from == null) {
          _reply('503 RNFR required first');
        } else if (to == null) {
          _reply('550 Invalid path');
        } else {
          try {
            final t = await FileSystemEntity.type(from);
            if (t == FileSystemEntityType.directory) {
              await Directory(from).rename(to);
            } else {
              await File(from).rename(to);
            }
            _reply('250 Renamed');
          } catch (_) {
            _reply('550 Rename failed');
          }
        }
      case 'ABOR':
        _closeData();
        _reply('226 Nothing to abort');
      case 'AVBL':
        _reply('213 ${1 << 40}');
      case 'ALLO':
        _reply('200 OK');
      case 'SITE':
        _reply('502 SITE not implemented');
      default:
        _reply('502 Command not implemented');
    }
  }

  // ---- data connection plumbing ----------------------------------------------------------

  void _closeData() {
    try {
      _activeData?.destroy();
    } catch (_) {}
    _activeData = null;
  }

  void _dropPasv() {
    try {
      _pasv?.close();
    } catch (_) {}
    _pasv = null;
    _pasvConn = null;
  }

  Future<void> _pasvStart(bool extended) async {
    _dropPasv();
    _activeHost = null;
    ServerSocket? ss;
    if (srv.pasvMin > 0 && srv.pasvMax >= srv.pasvMin) {
      final r = Random();
      final span = srv.pasvMax - srv.pasvMin + 1;
      for (var i = 0; i < span && ss == null; i++) {
        final p = srv.pasvMin + (r.nextInt(span) + i) % span;
        try {
          ss = await ServerSocket.bind(InternetAddress.anyIPv4, p);
        } catch (_) {}
      }
    } else {
      try {
        ss = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
      } catch (_) {}
    }
    if (ss == null) {
      _reply('425 Cannot open passive port');
      return;
    }
    _pasv = ss;
    final conn = Completer<Socket>();
    _pasvConn = conn;
    ss.listen((s) {
      if (!conn.isCompleted) {
        conn.complete(s);
      } else {
        s.destroy();
      }
    }, onError: (_) {});
    if (extended) {
      _reply('229 Entering Extended Passive Mode (|||${ss.port}|)');
    } else {
      var ip = ctrl.address.type == InternetAddressType.IPv4 && !ctrl.address.isLoopback ? ctrl.address.address : srv.lanIp;
      if (ctrl.address.isLoopback) ip = '127.0.0.1';
      final h = ip.split('.');
      _reply('227 Entering Passive Mode (${h.join(',')},${ss.port >> 8},${ss.port & 255})');
    }
  }

  void _port(String arg) {
    final p = arg.split(',').map((e) => int.tryParse(e.trim())).toList();
    if (p.length != 6 || p.contains(null)) {
      _reply('501 Bad PORT');
      return;
    }
    final ip = p.sublist(0, 4).join('.');
    // Only allow active connections back to the control peer (prevents bounce attacks).
    if (ip != remoteIp) {
      _reply('501 Address must match control connection');
      return;
    }
    _dropPasv();
    _activeHost = InternetAddress(ip);
    _activePort = (p[4]! << 8) | p[5]!;
    _reply('200 PORT OK');
  }

  void _eprt(String arg) {
    final parts = arg.split('|');
    if (parts.length < 4) {
      _reply('501 Bad EPRT');
      return;
    }
    final addr = parts[2];
    final port = int.tryParse(parts[3]);
    if (port == null || addr != remoteIp) {
      _reply('501 Bad EPRT');
      return;
    }
    _dropPasv();
    _activeHost = InternetAddress(addr);
    _activePort = port;
    _reply('200 EPRT OK');
  }

  Future<Socket?> _openData() async {
    try {
      Socket s;
      if (_pasvConn != null) {
        s = await _pasvConn!.future.timeout(const Duration(seconds: 30));
        _dropPasv();
      } else if (_activeHost != null) {
        s = await Socket.connect(_activeHost, _activePort, timeout: const Duration(seconds: 15));
        _activeHost = null;
      } else {
        _reply('425 Use PASV or PORT first');
        return null;
      }
      tuneSocket(s);
      _activeData = s;
      return s;
    } catch (e, st) {
      srv.onLog?.call('error', 'FTP data connection failed for $remoteIp: $e', st.toString());
      _dropPasv();
      _reply('425 Can\'t open data connection');
      return null;
    }
  }

  // ---- commands ---------------------------------------------------------------------------

  /// One-line OS reason for an I/O failure, so the other device can show the real cause.
  static String _why(Object e) {
    if (e is FileSystemException) return '${e.osError?.message ?? e.message} (errno ${e.osError?.errorCode ?? 0})';
    return e.toString().split(RegExp(r'\s+')).join(' ');
  }

  Future<List<FtpEntry>?> _entries(String localPath) async {
    final dir = Directory(localPath);
    if (!await dir.exists()) {
      _lastListError = 'not found: $localPath';
      srv.onLog?.call('error', 'Listing failed, folder not found: $localPath');
      return null;
    }
    final out = <FtpEntry>[];
    await for (final e in dir.list(followLinks: false)) {
      final name = e.uri.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => '');
      final n = Uri.decodeComponent(name);
      if (n.isEmpty || isHiddenName(n)) continue;
      try {
        final st = await e.stat();
        out.add(FtpEntry(n, st.type == FileSystemEntityType.directory,
            st.type == FileSystemEntityType.directory ? 0 : st.size, st.modified, st.changed));
      } catch (_) {}
    }
    return out;
  }

  Future<void> _list(String cmd, String arg) async {
    var a = arg;
    while (a.startsWith('-')) {
      final i = a.indexOf(' ');
      a = i < 0 ? '' : a.substring(i + 1);
    }
    final target = srv.resolve(cwd, a.trim().isEmpty ? '.' : a.trim());
    if (target == null) {
      _reply('550 Invalid path');
      return;
    }
    final isFile = await FileSystemEntity.isFile(target);
    List<FtpEntry>? entries;
    if (isFile) {
      final st = await File(target).stat();
      entries = [FtpEntry(target.split(Platform.pathSeparator).last, false, st.size, st.modified, st.changed)];
    } else {
      entries = await _entries(target);
    }
    if (entries == null) {
      _reply('550 No such directory ($_lastListError)');
      return;
    }
    final data = await _openData();
    if (data == null) return;
    _reply('150 Here comes the listing');
    try {
      final b = StringBuffer();
      for (final e in entries) {
        switch (cmd) {
          case 'MLSD':
            b.write('${formatMlsdLine(e)}\r\n');
          case 'NLST':
            b.write('${e.name}\r\n');
          default:
            b.write('${formatUnixList(e)}\r\n');
        }
      }
      data.add(utf8.encode(b.toString()));
      await data.flush();
      await data.close();
      _reply('226 Listing complete');
    } catch (_) {
      _reply('426 Connection closed; listing aborted');
    } finally {
      _closeData();
    }
  }

  Future<void> _mlst(String arg) async {
    final p = srv.resolve(cwd, arg.trim().isEmpty ? '.' : arg.trim());
    if (p == null || await FileSystemEntity.type(p) == FileSystemEntityType.notFound) {
      _reply('550 Not found');
      return;
    }
    final st = await FileStat.stat(p);
    final isDir = st.type == FileSystemEntityType.directory;
    final e = FtpEntry('', isDir, isDir ? 0 : st.size, st.modified, st.changed);
    final fact = formatMlsdLine(e); // ends with "; " before the (empty) name
    _reply('250-Listing ${srv.ftpPathOf(cwd, arg.isEmpty ? '.' : arg)}\r\n $fact${srv.ftpPathOf(cwd, arg.isEmpty ? '.' : arg)}\r\n250 End');
  }

  Future<void> _statList(String arg) async {
    final p = srv.resolve(cwd, arg.trim());
    final list = p == null ? null : await _entries(p);
    if (list == null) {
      _reply('550 No such directory');
      return;
    }
    _multi(213, 'Status of $arg', list.map(formatUnixList).toList(), 'End of status');
  }

  Future<void> _retr(String arg) async {
    final p = srv.resolve(cwd, arg);
    final offset = rest;
    rest = 0;
    if (p == null || !await FileSystemEntity.isFile(p)) {
      _reply('550 File not found');
      return;
    }
    final file = File(p);
    RandomAccessFile raf;
    try {
      raf = await file.open();
    } catch (_) {
      _reply('550 Cannot open file');
      return;
    }
    final len = await raf.length();
    if (offset > len) {
      await raf.close();
      _reply('554 Bad restart offset');
      return;
    }
    final data = await _openData();
    if (data == null) {
      await raf.close();
      return;
    }
    final id = srv.nextId();
    final ftpPath = srv.ftpPathOf(cwd, arg);
    srv.onEvent?.call(FtpServerEvent('begin', id, 'RETR', ftpPath, remoteIp, true));
    _transferActive = true;
    _abortRequested = false;
    _reply('150 Opening data connection');
    var ok = false;
    try {
      await raf.setPosition(offset);
      // Double-buffered pump: read the next chunk while the previous one is flushed to the socket.
      const chunk = 1 << 20;
      var a = Uint8List(chunk), b = Uint8List(chunk);
      var remaining = len - offset;
      Future<void>? pending;
      while (remaining > 0) {
        final want = remaining < chunk ? remaining : chunk;
        final n = await raf.readInto(a, 0, want);
        if (n <= 0) break;
        if (pending != null) await pending;
        data.add(Uint8List.sublistView(a, 0, n));
        pending = data.flush();
        remaining -= n;
        final t = a;
        a = b;
        b = t;
      }
      if (pending != null) await pending;
      await data.close();
      ok = !_abortRequested;
    } catch (_) {
      ok = false;
    } finally {
      _transferActive = false;
      await raf.close();
      _closeData();
    }
    srv.onEvent?.call(FtpServerEvent('end', id, 'RETR', ftpPath, remoteIp, ok));
    if (_abortRequested) {
      _reply('426 Transfer aborted');
      _reply('226 Abort successful');
    } else {
      _reply(ok ? '226 Transfer complete' : '426 Connection closed; transfer aborted');
    }
  }

  Future<void> _stor(String arg, {required bool append}) async {
    final p = srv.resolve(cwd, arg);
    final offset = rest;
    rest = 0;
    if (p == null || p == srv.root) {
      _reply('550 Invalid path');
      return;
    }
    final file = File(p);
    IOSink sink;
    try {
      await file.parent.create(recursive: true);
      if (append) {
        sink = file.openWrite(mode: FileMode.append);
      } else if (offset > 0) {
        final len = await file.exists() ? await file.length() : 0;
        if (offset > len) {
          _reply('554 Bad restart offset');
          return;
        }
        final raf = await file.open(mode: FileMode.append);
        await raf.truncate(offset);
        await raf.close();
        sink = file.openWrite(mode: FileMode.append);
      } else {
        sink = file.openWrite();
      }
    } catch (e, st) {
      srv.onLog?.call('error', 'STOR cannot create $p: ${_why(e)}', st.toString());
      _reply('550 Cannot create file: ${_why(e)} [$p]');
      return;
    }
    final data = await _openData();
    if (data == null) {
      await sink.close().catchError((_) {});
      return;
    }
    final id = srv.nextId();
    final ftpPath = srv.ftpPathOf(cwd, arg);
    final cmd = append ? 'APPE' : 'STOR';
    srv.onEvent?.call(FtpServerEvent('begin', id, cmd, ftpPath, remoteIp, true));
    _transferActive = true;
    _abortRequested = false;
    _reply('150 Ready to receive');
    var ok = false;
    String? failCode;
    try {
      await sink.addStream(data);
      await sink.flush();
      ok = !_abortRequested;
    } on FileSystemException catch (e, st) {
      srv.onLog?.call('error', 'STOR write failed for $ftpPath: ${_why(e)}', st.toString());
      failCode = (e.osError?.errorCode == 28 || e.osError?.errorCode == 112) ? '452 Insufficient storage' : '451 Local write error';
    } catch (_) {
      ok = false;
    } finally {
      _transferActive = false;
      await sink.close().catchError((_) {});
      _closeData();
    }
    srv.onEvent?.call(FtpServerEvent('end', id, cmd, ftpPath, remoteIp, ok));
    if (failCode != null) {
      _reply(failCode);
    } else if (_abortRequested) {
      _reply('426 Transfer aborted');
      _reply('226 Abort successful');
    } else {
      _reply(ok ? '226 Transfer complete' : '426 Connection closed; transfer aborted');
    }
  }
}
