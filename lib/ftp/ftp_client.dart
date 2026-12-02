import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'entry.dart';
import 'limiter.dart';

class FtpException implements Exception {
  final int code;
  final String message;
  FtpException(this.code, this.message);
  @override
  String toString() => 'FTP $code $message';
}

class CancelledException implements Exception {
  @override
  String toString() => 'cancelled';
}

class CancelToken {
  bool _cancelled = false;
  final List<void Function()> _hooks = [];
  bool get isCancelled => _cancelled;
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final h in _hooks.toList()) {
      try {
        h();
      } catch (_) {}
    }
  }

  void onCancel(void Function() f) {
    if (_cancelled) {
      f();
    } else {
      _hooks.add(f);
    }
  }

  void throwIfCancelled() {
    if (_cancelled) throw CancelledException();
  }
}

class FtpReply {
  final int code;
  final List<String> lines;
  FtpReply(this.code, this.lines);
  String get text => lines.isEmpty ? '' : lines.last.length > 4 ? lines.last.substring(4) : lines.last;
  bool get ok => code >= 200 && code < 400;
}

/// Plain-FTP client on raw sockets: resume, rate limit, cancel, EPSV/PASV, MLSD/LIST.
class FtpClient {
  final String host;
  final int port;
  final String user;
  final String pass;
  final Duration connectTimeout;
  final Duration replyTimeout;
  final Duration dataIdle;

  Socket? _sock;
  StreamSubscription<String>? _sub;
  final Queue<String> _lines = Queue();
  Completer<void>? _wake;
  bool _dead = false;
  bool _mlsd = true;
  bool _epsv = true;
  Set<String> features = {};

  FtpClient(this.host, this.port, this.user, this.pass,
      {this.connectTimeout = const Duration(seconds: 8),
      this.replyTimeout = const Duration(seconds: 30),
      this.dataIdle = const Duration(seconds: 20)});

  bool get isConnected => _sock != null && !_dead;

  Future<void> connect([CancelToken? cancel]) async {
    close();
    _dead = false;
    _lines.clear();
    try {
      final s = await Socket.connect(host, port, timeout: connectTimeout);
      tuneSocket(s, buffer: 64 << 10);
      _sock = s;
      _sub = s
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen((l) {
        _lines.add(l);
        _wake?.complete();
        _wake = null;
      }, onDone: _onDead, onError: (_) => _onDead(), cancelOnError: true);
      cancel?.onCancel(close);
      var r = await _reply();
      if (r.code != 220) throw FtpException(r.code, r.text);
      r = await cmd('USER $user');
      if (r.code == 331) {
        r = await cmd('PASS $pass');
      }
      if (r.code != 230) throw FtpException(r.code, r.text);
      final f = await cmd('FEAT');
      if (f.code == 211) {
        features = f.lines.skip(1).where((l) => l.startsWith(' ')).map((l) => l.trim().toUpperCase()).toSet();
        _mlsd = features.any((x) => x.startsWith('MLSD') || x.startsWith('MLST'));
        _epsv = features.contains('EPSV');
      }
      if (features.contains('UTF8')) await cmd('OPTS UTF8 ON');
      await cmd('TYPE I');
    } catch (e) {
      close();
      if (cancel?.isCancelled ?? false) throw CancelledException();
      rethrow;
    }
  }

  void _onDead() {
    _dead = true;
    _wake?.complete();
    _wake = null;
  }

  void close() {
    _dead = true;
    try {
      _sub?.cancel();
    } catch (_) {}
    try {
      _sock?.destroy();
    } catch (_) {}
    _sock = null;
    _sub = null;
    _wake?.complete();
    _wake = null;
  }

  Future<String> _line(Duration timeout) async {
    final end = DateTime.now().add(timeout);
    while (_lines.isEmpty) {
      if (_dead) throw const SocketException('Connection closed by the other device');
      final left = end.difference(DateTime.now());
      if (left <= Duration.zero) throw TimeoutException('The other device stopped responding');
      _wake ??= Completer<void>();
      await _wake!.future.timeout(left, onTimeout: () {});
    }
    return _lines.removeFirst();
  }

  Future<FtpReply> _reply([Duration? timeout]) async {
    final t = timeout ?? replyTimeout;
    final first = await _line(t);
    final lines = [first];
    final m = RegExp(r'^(\d{3})([ -])').firstMatch(first);
    if (m == null) throw FtpException(0, 'Bad reply: $first');
    final code = int.parse(m[1]!);
    if (m[2] == '-') {
      while (true) {
        final l = await _line(t);
        lines.add(l);
        if (l.length >= 4 && l.startsWith('$code ')) break;
        if (l.length == 3 && l == '$code') break;
      }
    }
    return FtpReply(code, lines);
  }

  Future<FtpReply> cmd(String line, {Duration? timeout}) async {
    final s = _sock;
    if (s == null || _dead) throw const SocketException('Not connected');
    s.add(utf8.encode('$line\r\n'));
    return _reply(timeout);
  }

  Future<FtpReply> _expect(String line, List<int> codes) async {
    final r = await cmd(line);
    if (!codes.contains(r.code) && !codes.contains(r.code ~/ 100 * 100)) {
      throw FtpException(r.code, r.text);
    }
    return r;
  }

  // ---- data connections --------------------------------------------------------------------

  Future<Socket> _openData() async {
    if (_epsv) {
      final r = await cmd('EPSV');
      if (r.code == 229) {
        final m = RegExp(r'\(\|\|\|(\d+)\|\)').firstMatch(r.lines.last);
        if (m != null) {
          final s = await Socket.connect(host, int.parse(m[1]!), timeout: connectTimeout);
          tuneSocket(s);
          return s;
        }
      }
    }
    final r = await _expect('PASV', [227]);
    final m = RegExp(r'(\d+),(\d+),(\d+),(\d+),(\d+),(\d+)').firstMatch(r.lines.last);
    if (m == null) throw FtpException(r.code, 'Bad PASV reply');
    final p = (int.parse(m[5]!) << 8) | int.parse(m[6]!);
    // Use the control host: the announced address can be wrong behind NAT.
    final s = await Socket.connect(host, p, timeout: connectTimeout);
    tuneSocket(s);
    return s;
  }

  // ---- metadata ----------------------------------------------------------------------------

  Future<List<FtpEntry>> list(String path) async {
    final data = await _openData();
    final bytesF = _collect(data);
    FtpReply r;
    try {
      r = await cmd(_mlsd ? 'MLSD ${_arg(path)}' : 'LIST ${_arg(path)}');
    } catch (e) {
      data.destroy();
      rethrow;
    }
    if (r.code >= 400) {
      data.destroy();
      if (_mlsd && (r.code == 500 || r.code == 502 || r.code == 501)) {
        _mlsd = false;
        return list(path);
      }
      throw FtpException(r.code, r.text);
    }
    final text = utf8.decode(await bytesF.timeout(replyTimeout), allowMalformed: true);
    final end = await _reply();
    if (end.code >= 400) throw FtpException(end.code, end.text);
    final out = <FtpEntry>[];
    for (final line in const LineSplitter().convert(text)) {
      final e = _mlsd ? parseMlsdLine(line) : parseListLine(line);
      if (e != null && !isHiddenName(e.name)) out.add(e);
    }
    return out;
  }

  Future<Uint8List> _collect(Socket s) async {
    final b = BytesBuilder(copy: false);
    await for (final c in s) {
      b.add(c);
    }
    return b.takeBytes();
  }

  String _arg(String p) => p.isEmpty ? '/' : p;

  Future<int?> size(String path) async {
    final r = await cmd('SIZE ${_arg(path)}');
    if (r.code == 213) return int.tryParse(r.text.trim());
    return null;
  }

  Future<bool> exists(String path) async => (await size(path)) != null;

  Future<bool> dirExists(String path) async {
    final r = await cmd('CWD ${_arg(path)}');
    await cmd('CWD /');
    return r.code == 250;
  }

  Future<void> mkdirs(String path) async {
    final parts = path.split('/').where((e) => e.isNotEmpty).toList();
    var cur = '';
    for (final p in parts) {
      cur += '/$p';
      final r = await cmd('MKD $cur');
      if (r.code >= 400 && !(await dirExists(cur))) throw FtpException(r.code, r.text);
    }
  }

  Future<void> rename(String from, String to) async {
    await _expect('RNFR $from', [350]);
    await _expect('RNTO $to', [250]);
  }

  Future<void> deleteFile(String path) async => _expect('DELE $path', [250]);

  Future<void> deleteDir(String path) async => _expect('RMD $path', [250]);

  /// Recursive delete: list + delete children, then the folder itself.
  Future<void> deleteRecursive(String path, bool isDir) async {
    if (!isDir) return deleteFile(path);
    for (final e in await list(path)) {
      await deleteRecursive('${path.endsWith('/') ? path : '$path/'}${e.name}', e.isDir);
    }
    await deleteDir(path);
  }

  // ---- transfers ---------------------------------------------------------------------------

  /// Downloads [remote] into [local], continuing at [offset]. [onBytes] reports bytes of this session.
  Future<void> download(String remote, File local,
      {int offset = 0,
      void Function(int n)? onBytes,
      RateLimiter? limiter,
      CancelToken? cancel}) async {
    cancel?.throwIfCancelled();
    await local.parent.create(recursive: true);
    if (offset > 0) {
      final raf = await local.open(mode: FileMode.append);
      await raf.truncate(offset);
      await raf.close();
    }
    final sink = local.openWrite(mode: offset > 0 ? FileMode.append : FileMode.write);
    Socket? data;
    try {
      data = await _openData();
      cancel?.onCancel(() => data?.destroy());
      if (offset > 0) await _expect('REST $offset', [350]);
      final r = await cmd('RETR $remote');
      if (r.code >= 400) throw FtpException(r.code, r.text);
      final lim = limiter ?? RateLimiter(0);
      await sink.addStream(data.timeout(dataIdle, onTimeout: (s) {
        s.addError(TimeoutException('The other device stopped sending data'));
        s.close();
      }).asyncMap((c) async {
        await lim.take(c.length);
        onBytes?.call(c.length);
        return c;
      }));
      await sink.flush();
      cancel?.throwIfCancelled();
      final end = await _reply(const Duration(seconds: 30));
      if (end.code >= 400) throw FtpException(end.code, end.text);
    } catch (e) {
      data?.destroy();
      cancel?.throwIfCancelled();
      rethrow;
    } finally {
      await sink.close().catchError((_) {});
    }
  }

  /// Uploads [local] to [remote], resuming at [offset] when > 0.
  Future<void> upload(File local, String remote,
      {int offset = 0,
      void Function(int n)? onBytes,
      RateLimiter? limiter,
      CancelToken? cancel}) async {
    cancel?.throwIfCancelled();
    final raf = await local.open();
    Socket? data;
    try {
      final len = await raf.length();
      data = await _openData();
      cancel?.onCancel(() => data?.destroy());
      if (offset > 0) await _expect('REST $offset', [350]);
      final r = await cmd('STOR $remote');
      if (r.code >= 400) throw FtpException(r.code, r.text);
      await raf.setPosition(offset);
      final lim = limiter ?? RateLimiter(0);
      const chunk = 1 << 20;
      var a = Uint8List(chunk), b = Uint8List(chunk);
      var remaining = len - offset;
      Future<void>? pending;
      while (remaining > 0) {
        cancel?.throwIfCancelled();
        final want = remaining < chunk ? remaining : chunk;
        final n = await raf.readInto(a, 0, want);
        if (n <= 0) break;
        await lim.take(n);
        if (pending != null) await pending.timeout(dataIdle);
        data.add(Uint8List.sublistView(a, 0, n));
        pending = data.flush();
        onBytes?.call(n);
        remaining -= n;
        final t = a;
        a = b;
        b = t;
      }
      if (pending != null) await pending.timeout(dataIdle);
      await data.close();
      cancel?.throwIfCancelled();
      final end = await _reply(const Duration(seconds: 60));
      if (end.code >= 400) throw FtpException(end.code, end.text);
    } catch (e) {
      data?.destroy();
      cancel?.throwIfCancelled();
      rethrow;
    } finally {
      await raf.close();
    }
  }
}
