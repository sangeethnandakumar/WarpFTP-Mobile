import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;

import '../ftp/ftp_client.dart';
import '../ftp/limiter.dart';
import 'zip.dart';

/// A running worker isolate. Messages from it are `Map`s: `{t:'p',bytes,total,speed}`,
/// `{t:'phase',i,n}`, and exactly one final `{t:'done'}` or `{t:'error',kind,code,msg}` or `{t:'cancelled'}`.
class IsolateTask {
  final Isolate _iso;
  SendPort? _cmd;
  final Completer<Map> _result = Completer<Map>();
  bool _cancelRequested = false;

  IsolateTask._(this._iso);

  Future<Map> get result => _result.future;

  static Future<IsolateTask> spawn(void Function(Map) entry, Map<String, Object?> args,
      {void Function(Map)? onMessage}) async {
    final rx = ReceivePort();
    final iso = await Isolate.spawn(entry, {...args, 'tx': rx.sendPort}, errorsAreFatal: true);
    final t = IsolateTask._(iso);
    final exit = ReceivePort();
    iso.addOnExitListener(exit.sendPort);
    exit.listen((_) {
      exit.close();
      if (!t._result.isCompleted) t._result.complete({'t': t._cancelRequested ? 'cancelled' : 'error', 'kind': 'crash', 'msg': 'worker exited'});
      rx.close();
    });
    rx.listen((m) {
      if (m is! Map) return;
      switch (m['t']) {
        case 'ready':
          t._cmd = m['cmd'] as SendPort;
          if (t._cancelRequested) t._cmd!.send('cancel');
        case 'done' || 'error' || 'cancelled':
          if (!t._result.isCompleted) t._result.complete(m);
          iso.kill(priority: Isolate.beforeNextEvent);
        default:
          onMessage?.call(m);
      }
    });
    return t;
  }

  /// Asks the worker to stop cleanly (closes its sockets); kills it if it does not stop in time.
  void cancel({bool kill = false}) {
    _cancelRequested = true;
    _cmd?.send('cancel');
    if (kill) {
      _iso.kill(priority: Isolate.immediate);
    } else {
      Future<void>.delayed(const Duration(seconds: 3), () => _iso.kill(priority: Isolate.immediate));
    }
  }
}

// ------------------------------------------------------------------------------------------
// Transfer worker (file / directory up- and download over a dedicated FTP connection)
// ------------------------------------------------------------------------------------------

class _Progress {
  final SendPort tx;
  int bytes;
  int total;
  final Stopwatch _sw = Stopwatch()..start();
  int _lastSendMs = 0;
  int _winMs = 0, _winBytes = 0;
  double speed = 0;
  _Progress(this.tx, this.bytes, this.total);

  void add(int n) {
    bytes += n;
    final now = _sw.elapsedMilliseconds;
    if (now - _lastSendMs >= 250) _emit(now);
  }

  void _emit(int now) {
    if (now - _winMs >= 900 || _winMs == 0) {
      final dt = (now - _winMs) / 1000.0;
      speed = dt > 0 ? (bytes - _winBytes) / dt : 0;
      _winMs = now;
      _winBytes = bytes;
    }
    _lastSendMs = now;
    tx.send({'t': 'p', 'bytes': bytes, 'total': total, 'speed': speed});
  }

  void flush() => _emit(_sw.elapsedMilliseconds);
}

bool _transient(Object e) =>
    e is SocketException ||
    e is TimeoutException ||
    e is HandshakeException ||
    (e is FtpException && (e.code >= 400 && e.code < 500 || e.code == 0)) ||
    (e is IOException && e is! FileSystemException);

/// Entry point: `args` keys: tx, kind (upFile|downFile|upDir|downDir), host, port, user, pass,
/// local, remote, limit (bytes/s), resume (bool), total (known total or 0), baseBytes.
void transferWorker(Map args) async {
  final tx = args['tx'] as SendPort;
  final cmd = ReceivePort();
  final cancel = CancelToken();
  cmd.listen((m) {
    if (m == 'cancel') cancel.cancel();
  });
  tx.send({'t': 'ready', 'cmd': cmd.sendPort});

  final limit = (args['limit'] as int?) ?? 0;
  final resume = args['resume'] as bool;
  final prog = _Progress(tx, 0, (args['total'] as int?) ?? 0);
  FtpClient? client;
  try {
    // retry transient failures 3x with backoff; every retry resumes from what is on disk
    var attempt = 0;
    var useResume = resume;
    while (true) {
      try {
        client = FtpClient(args['host'] as String, args['port'] as int, args['user'] as String, args['pass'] as String);
        await client.connect(cancel);
        final lim = RateLimiter(limit);
        prog.bytes = 0; // each attempt recomputes absolute progress from what is already on disk
        switch (args['kind']) {
          case 'upFile':
            await _upFile(client, File(args['local'] as String), args['remote'] as String, useResume, prog, lim, cancel);
          case 'downFile':
            await _downFile(client, args['remote'] as String, File(args['local'] as String), useResume, prog, lim, cancel);
          case 'upDir':
            await _upDir(client, args['local'] as String, args['remote'] as String, useResume, prog, lim, cancel);
          case 'downDir':
            await _downDir(client, args['remote'] as String, args['local'] as String, useResume, prog, lim, cancel);
        }
        prog.flush();
        client.close();
        tx.send({'t': 'done'});
        break;
      } catch (e) {
        client?.close();
        if (cancel.isCancelled || e is CancelledException) rethrow;
        if (!_transient(e) || ++attempt > 3) rethrow;
        useResume = true;
        await Future<void>.delayed(Duration(seconds: 1 << (attempt - 1)));
        if (cancel.isCancelled) throw CancelledException();
      }
    }
  } on CancelledException {
    tx.send({'t': 'cancelled'});
  } catch (e, st) {
    if (cancel.isCancelled) {
      tx.send({'t': 'cancelled'});
    } else {
      String kind = 'other';
      int code = 0;
      if (e is FtpException) {
        kind = 'ftp';
        code = e.code;
      } else if (e is TimeoutException) {
        kind = 'timeout';
      } else if (e is FileSystemException) {
        kind = 'fs';
        code = e.osError?.errorCode ?? 0;
      } else if (e is SocketException || e is IOException) {
        kind = 'net';
      }
      tx.send({'t': 'error', 'kind': kind, 'code': code, 'msg': e.toString(), 'stack': st.toString()});
    }
  } finally {
    client?.close();
    cmd.close();
  }
}

Future<void> _upFile(FtpClient c, File local, String remote, bool resume, _Progress prog, RateLimiter lim, CancelToken cancel) async {
  final total = await local.length();
  if (prog.total == 0) prog.total = total;
  var offset = 0;
  if (resume) {
    final rs = await c.size(remote);
    if (rs != null && rs <= total) offset = rs;
  }
  if (offset == total && total > 0) {
    prog.bytes += total; // already complete
    return;
  }
  if (offset > 0) prog.bytes += offset;
  await c.upload(local, remote, offset: offset, onBytes: prog.add, limiter: lim, cancel: cancel);
}

Future<void> _downFile(FtpClient c, String remote, File local, bool resume, _Progress prog, RateLimiter lim, CancelToken cancel) async {
  final remoteSize = await c.size(remote);
  if (remoteSize == null) throw FtpException(550, 'File not found');
  if (prog.total == 0) prog.total = remoteSize;
  var offset = 0;
  if (resume && await local.exists()) {
    final ls = await local.length();
    if (ls <= remoteSize) offset = ls;
  }
  if (offset == remoteSize) {
    prog.bytes += remoteSize;
    return;
  }
  if (offset > 0) prog.bytes += offset;
  await c.download(remote, local, offset: offset, onBytes: prog.add, limiter: lim, cancel: cancel);
}

Future<void> _upDir(FtpClient c, String localDir, String remoteDir, bool resume, _Progress prog, RateLimiter lim, CancelToken cancel) async {
  // walk once to learn the total (folders count their files)
  final files = <(File, String)>[];
  final dirs = <String>[];
  var total = 0;
  await for (final e in Directory(localDir).list(recursive: true, followLinks: false)) {
    final rel = p.relative(e.path, from: localDir).replaceAll('\\', '/');
    if (e is Directory) {
      dirs.add('$remoteDir/$rel');
    } else if (e is File) {
      files.add((e, '$remoteDir/$rel'));
      total += await e.length();
    }
  }
  prog.total = total;
  prog.flush();
  await c.mkdirs(remoteDir);
  for (final d in dirs) {
    cancel.throwIfCancelled();
    await c.mkdirs(d);
  }
  // one listing per remote folder gives sizes without a SIZE round trip per file
  final remoteSizes = <String, Map<String, int>>{};
  for (final (f, remote) in files) {
    cancel.throwIfCancelled();
    final parent = remote.substring(0, remote.lastIndexOf('/'));
    final name = remote.substring(remote.lastIndexOf('/') + 1);
    final sizes = remoteSizes[parent] ??= {for (final e in await c.list(parent)) if (!e.isDir) e.name: e.size};
    final len = await f.length();
    final rs = sizes[name];
    if (rs == len && len > 0) {
      prog.bytes += len; // Update semantic: already complete
      continue;
    }
    final off = resume && rs != null && rs < len ? rs : 0;
    if (off > 0) prog.bytes += off;
    await c.upload(f, remote, offset: off, onBytes: prog.add, limiter: lim, cancel: cancel);
  }
}

Future<void> _downDir(FtpClient c, String remoteDir, String localDir, bool resume, _Progress prog, RateLimiter lim, CancelToken cancel) async {
  final files = <(String remote, String rel, int size)>[];
  final dirs = <String>[];
  Future<void> walk(String r, String rel) async {
    cancel.throwIfCancelled();
    for (final e in await c.list(r)) {
      final rp = '${r.endsWith('/') ? r : '$r/'}${e.name}';
      final rr = rel.isEmpty ? e.name : '$rel/${e.name}';
      if (e.isDir) {
        dirs.add(rr);
        await walk(rp, rr);
      } else {
        files.add((rp, rr, e.size));
      }
    }
  }

  await walk(remoteDir, '');
  prog.total = files.fold<int>(0, (a, f) => a + f.$3);
  prog.flush();
  await Directory(localDir).create(recursive: true);
  for (final d in dirs) {
    await Directory(p.join(localDir, d)).create(recursive: true);
  }
  for (final (remote, rel, size) in files) {
    cancel.throwIfCancelled();
    final local = File(p.join(localDir, rel));
    var off = 0;
    if (await local.exists()) {
      final ls = await local.length();
      if (ls == size && size > 0) {
        prog.bytes += size;
        continue;
      }
      if (resume && ls < size) off = ls;
    }
    if (off > 0) prog.bytes += off;
    await c.download(remote, local, offset: off, onBytes: prog.add, limiter: lim, cancel: cancel);
  }
}

// ------------------------------------------------------------------------------------------
// Pack / unpack worker (zip work never runs on the UI isolate)
// ------------------------------------------------------------------------------------------

void packWorker(Map args) async {
  final tx = args['tx'] as SendPort;
  final cmd = ReceivePort();
  var cancelled = false;
  cmd.listen((m) {
    if (m == 'cancel') cancelled = true;
  });
  tx.send({'t': 'ready', 'cmd': cmd.sendPort});
  try {
    final items = (args['items'] as List).map((e) => BundleItem(e['path'], e['isDir'], e['name'])).toList();
    await createBundle(args['zip'] as String, items,
        progress: (i, n) => tx.send({'t': 'phase', 'i': i, 'n': n}), cancelled: () => cancelled);
    tx.send({'t': 'done'});
  } catch (e) {
    tx.send(cancelled ? {'t': 'cancelled'} : {'t': 'error', 'kind': e is FileSystemException ? 'fs' : 'other', 'code': 0, 'msg': e.toString()});
  } finally {
    cmd.close();
  }
}

void unpackWorker(Map args) async {
  final tx = args['tx'] as SendPort;
  try {
    await extractBundle(args['zip'] as String, args['dest'] as String);
    tx.send({'t': 'done'});
  } catch (e) {
    tx.send({'t': 'error', 'kind': e is FileSystemException ? 'fs' : 'other', 'code': 0, 'msg': e.toString()});
  }
}

