import 'dart:async';
import 'dart:isolate';

import '../services/app_log.dart';
import 'ftp_server.dart';

/// Runs [FtpServer] in its own isolate so file pumping never janks the UI.
class FtpServerHost {
  Isolate? _iso;
  SendPort? _cmd;
  ReceivePort? _rx;
  final StreamController<FtpServerEvent> _events = StreamController.broadcast();
  Stream<FtpServerEvent> get events => _events.stream;
  int port = 0;

  Future<int> start({
    required String root,
    required String user,
    required String password,
    required String lanIp,
    required int port,
  }) async {
    await stop();
    final rx = ReceivePort();
    _rx = rx;
    final ready = Completer<int>();
    rx.listen((m) {
      if (m is Map) {
        switch (m['t']) {
          case 'port':
            _cmd = m['cmd'] as SendPort;
            if (!ready.isCompleted) ready.complete(m['port'] as int);
          case 'error':
            if (!ready.isCompleted) ready.completeError(m['msg'] as String);
          case 'log':
            final lvl = m['level'] as String;
            appLog.add(lvl == 'error' ? LogLevel.error : lvl == 'warn' ? LogLevel.warn : LogLevel.info, 'ftp-server', m['msg'] as String, m['stack']);
          case 'ev':
            _events.add(FtpServerEvent(m['kind'], m['id'], m['cmd'], m['path'], m['ip'], m['ok']));
        }
      }
    });
    _iso = await Isolate.spawn(_entry, {
      'tx': rx.sendPort,
      'root': root,
      'user': user,
      'pass': password,
      'ip': lanIp,
      'port': port,
    });
    this.port = await ready.future.timeout(const Duration(seconds: 10));
    return this.port;
  }

  Future<void> stop() async {
    _cmd?.send('stop');
    await Future<void>.delayed(const Duration(milliseconds: 50));
    _iso?.kill(priority: Isolate.immediate);
    _iso = null;
    _cmd = null;
    _rx?.close();
    _rx = null;
  }

  static Future<void> _entry(Map<String, dynamic> a) async {
    final tx = a['tx'] as SendPort;
    final cmd = ReceivePort();
    final server = FtpServer(
      root: a['root'],
      user: a['user'],
      password: a['pass'],
      lanIp: a['ip'],
      onLog: (l, msg, [st]) => tx.send({'t': 'log', 'level': l, 'msg': msg, 'stack': st}),
      onEvent: (e) => tx.send({'t': 'ev', 'kind': e.kind, 'id': e.id, 'cmd': e.cmd, 'path': e.path, 'ip': e.remoteIp, 'ok': e.ok}),
    );
    try {
      final port = await server.start(a['port']);
      cmd.listen((m) async {
        if (m == 'stop') {
          await server.stop();
          cmd.close();
        }
      });
      tx.send({'t': 'port', 'port': port, 'cmd': cmd.sendPort});
    } catch (e) {
      tx.send({'t': 'error', 'msg': e.toString()});
      tx.send({'t': 'log', 'level': 'error', 'msg': 'FTP server failed to start: $e', 'stack': StackTrace.current.toString()});
    }
  }
}
