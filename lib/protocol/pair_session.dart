import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../ftp/ftp_client.dart';
import '../services/app_log.dart';

/// Callbacks into the app for everything the session does not handle itself.
abstract class PairHost {
  String get deviceId;
  String get deviceName;
  int get wsPort;
  int get ftpPort;
  String get ftpUser;
  String get ftpPass;
  void onRefresh(Map<String, dynamic> m);
  void onXfer(Map<String, dynamic> m);
  void onBundleRequest(Map<String, dynamic> m, Future<void> Function(Map<String, dynamic>) reply);
  void onUnbundleRequest(Map<String, dynamic> m, Future<void> Function(Map<String, dynamic>) reply);
  void onSessionChanged();
  void onSessionEnded(PairSession s);
}

/// One-to-one pairing: a WebSocket for control + an FTP client pointed at the peer's FTP server.
/// "Paired" only after (a) our FTP client connected and (b) the peer's `ready` arrived.
class PairSession {
  final WebSocket _ws;
  final String peerHost;
  final bool isServer;
  final PairHost host;

  String peerName = '';
  String peerId = '';
  int peerWsPort = 0; // the peer's control-server port: it also serves GET /stream for video preview
  bool isPaired = false;
  String endReason = '';
  FtpClient? ftp;
  int _ftpPort = 0;
  String _ftpUser = '', _ftpPass = '';
  bool _localReady = false, _peerReady = false, _closed = false;
  int _lastRx = DateTime.now().millisecondsSinceEpoch;
  final Completer<bool> _paired = Completer<bool>();
  Timer? _heartbeat, _handshakeTimer;
  Future<void> _gate = Future.value();
  final Map<String, Completer<String>> _pending = {};

  PairSession(this._ws, this.peerHost, this.isServer, this.host);

  Future<bool> get pairedFuture => _paired.future;
  bool get isClosed => _closed;
  int get peerFtpPort => _ftpPort;
  String get peerFtpUser => _ftpUser;
  String get peerFtpPass => _ftpPass;

  /// True once the peer told us its `ws` port and password: its videos can be streamed over HTTP.
  bool get canStream => isPaired && peerWsPort > 0 && _ftpPass.isNotEmpty;

  void start() {
    _ws.listen(_onData, onDone: () => close('The other device disconnected', sendBye: false),
        onError: (e, st) {
          appLog.error('pairing', e, st, 'WebSocket error');
          close('Connection lost', sendBye: false);
        }, cancelOnError: true);
    _send({
      'type': 'hello',
      'v': 1,
      'id': host.deviceId,
      'name': host.deviceName,
      'ws': host.wsPort,
      'ftp': {'port': host.ftpPort, 'user': host.ftpUser, 'pass': host.ftpPass},
      'caps': ['bundle', 'phase', 'stream'],
    });
    _handshakeTimer = Timer(const Duration(seconds: 15), () {
      if (!isPaired) close('Handshake timed out');
    });
    _heartbeat = Timer.periodic(const Duration(seconds: 2), (_) {
      if (DateTime.now().millisecondsSinceEpoch - _lastRx > 9000) {
        close('The other device stopped responding');
        return;
      }
      _send({'type': 'ping'});
    });
  }

  void _send(Map<String, dynamic> m) {
    if (_closed || _ws.readyState != WebSocket.open) return;
    try {
      _ws.add(jsonEncode(m));
    } catch (_) {
      close('Connection lost', sendBye: false);
    }
  }

  void notify(Map<String, dynamic> m) => _send(m);

  void _onData(dynamic data) {
    _lastRx = DateTime.now().millisecondsSinceEpoch;
    if (data is! String) return;
    if (data.length > (1 << 20)) return;
    Map<String, dynamic> m;
    try {
      final j = jsonDecode(data);
      if (j is! Map<String, dynamic>) return;
      m = j;
    } catch (_) {
      return;
    }
    switch (m['type']) {
      case 'hello':
        peerName = (m['name'] as String?) ?? '';
        peerId = (m['id'] as String?) ?? '';
        peerWsPort = m['ws'] is int ? m['ws'] as int : 0;
        final f = m['ftp'];
        if (f is Map) {
          _connectFtp(f['port'] as int, f['user'] as String, f['pass'] as String);
        }
      case 'ready':
        _peerReady = true;
        _check();
      case 'ping':
        _send({'type': 'pong'});
      case 'pong':
        break;
      case 'bye':
        close('The other device disconnected', sendBye: false);
      case 'xfer':
        host.onXfer(m);
      case 'refresh':
        if (isPaired) host.onRefresh(m);
      case 'bundle':
        host.onBundleRequest(m, (r) async => _send(r));
      case 'unbundle':
        host.onUnbundleRequest(m, (r) async => _send(r));
      case 'bundled':
      case 'unbundled':
        final c = _pending.remove(m['id']);
        c?.complete((m['error'] as String?) ?? '');
      default:
        break; // unknown types are ignored (forward compatibility)
    }
  }

  Future<void> _connectFtp(int port, String user, String pass) async {
    _ftpPort = port;
    _ftpUser = user;
    _ftpPass = pass;
    try {
      final c = FtpClient(peerHost, port, user, pass);
      await c.connect();
      if (_closed) {
        c.close();
        return;
      }
      ftp = c;
      _localReady = true;
      _send({'type': 'ready'});
      _check();
    } catch (e, st) {
      appLog.error('pairing', e, st, 'FTP client could not connect to $peerHost:$port');
      close('Couldn\'t reach the other device\'s file server: ${_short(e)}');
    }
  }

  static String _short(Object e) => e is FtpException ? e.message : e.toString().replaceFirst('Exception: ', '');

  void _check() {
    if (_localReady && _peerReady && !isPaired && !_closed) {
      isPaired = true;
      _handshakeTimer?.cancel();
      if (!_paired.isCompleted) _paired.complete(true);
      host.onSessionChanged();
    }
  }

  /// Runs a control-channel FTP operation: serialised, reconnects once on failure.
  Future<T> use<T>(Future<T> Function(FtpClient c) op) {
    final prev = _gate;
    final done = Completer<void>();
    _gate = done.future;
    return prev.then((_) async {
      try {
        for (var attempt = 0;; attempt++) {
          final c = ftp;
          if (c == null || !isPaired) throw StateError('Not paired');
          try {
            if (!c.isConnected) await c.connect();
            return await op(c);
          } on SocketException {
            if (attempt >= 1) rethrow;
            c.close();
          } on TimeoutException {
            if (attempt >= 1) rethrow;
            c.close();
          }
        }
      } finally {
        done.complete();
      }
    });
  }

  /// Sends [message] and waits for the matching reply (`bundled` / `unbundled`) with [id].
  Future<String> rpc(String id, Map<String, dynamic> message, CancelToken? cancel) {
    if (!isPaired) return Future.value('Not connected to the other device.');
    final c = Completer<String>();
    _pending[id] = c;
    cancel?.onCancel(() {
      _pending.remove(id);
      if (!c.isCompleted) c.completeError(CancelledException());
    });
    _send(message);
    return c.future;
  }

  Future<void> close(String reason, {bool sendBye = true}) async {
    if (_closed) return;
    _closed = true;
    endReason = reason;
    isPaired = false;
    _heartbeat?.cancel();
    _handshakeTimer?.cancel();
    if (sendBye && _ws.readyState == WebSocket.open) {
      try {
        _ws.add(jsonEncode({'type': 'bye'}));
        await Future<void>.delayed(const Duration(milliseconds: 150));
      } catch (_) {}
    }
    try {
      ftp?.close();
    } catch (_) {}
    ftp = null;
    try {
      await _ws.close().timeout(const Duration(milliseconds: 500));
    } catch (_) {}
    for (final c in _pending.values) {
      if (!c.isCompleted) c.complete('The connection to the other device was lost.');
    }
    _pending.clear();
    if (!_paired.isCompleted) _paired.complete(false);
    host.onSessionEnded(this);
  }
}
