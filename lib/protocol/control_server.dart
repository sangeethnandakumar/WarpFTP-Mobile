import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../services/app_log.dart';

const _wsGuid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

String wsAcceptKey(String key) => base64.encode(sha1.convert(utf8.encode(key + _wsGuid)).bytes);

/// WebSocket control server. HTTP upgrade done by hand (exactly like the desktop's ControlServer),
/// framing by dart:io. Accepts at most one peer.
class ControlServer {
  HttpServer? _server;
  String key = '';
  bool Function() hasSession = () => false;
  /// Called with the upgraded WebSocket and the peer's IPv4 address.
  void Function(WebSocket ws, String remoteIp)? onPeer;

  void Function(LogLevel level, String tag, String message, [Object? stack])? onLog;

  int get port => _server?.port ?? 0;

  Future<int> start(int port, String key) async {
    await stop();
    this.key = key;
    final s = await HttpServer.bind(InternetAddress.anyIPv4, port);
    s.idleTimeout = const Duration(seconds: 5);
    _server = s;
    s.listen(_handle, onError: (_) {});
    return s.port;
  }

  Future<void> stop() async {
    final s = _server;
    _server = null;
    try {
      await s?.close(force: true);
    } catch (_) {}
  }

  Future<void> _reply(HttpRequest r, int status) async {
    try {
      final sock = await r.response.detachSocket(writeHeaders: false);
      final text = switch (status) { 400 => 'Bad Request', 401 => 'Unauthorized', 409 => 'Conflict', _ => 'Error' };
      sock.add(ascii.encode('HTTP/1.1 $status $text\r\nContent-Length: 0\r\nConnection: close\r\n\r\n'));
      await sock.flush();
      sock.destroy();
    } catch (_) {}
  }

  Future<void> _handle(HttpRequest r) async {
    try {
      final wsKey = r.headers.value('sec-websocket-key');
      if (r.method != 'GET' || wsKey == null || wsKey.trim().isEmpty) {
        onLog?.call(LogLevel.warn, 'ws-server', 'Rejected (400) request from ${r.connectionInfo?.remoteAddress.address}: not a WebSocket upgrade');
        await _reply(r, 400);
        return;
      }
      if (r.uri.queryParameters['key'] != key) {
        onLog?.call(LogLevel.warn, 'ws-server', 'Rejected (401) from ${r.connectionInfo?.remoteAddress.address}: wrong key');
        await _reply(r, 401);
        return;
      }
      if (hasSession()) {
        onLog?.call(LogLevel.warn, 'ws-server', 'Rejected (409) from ${r.connectionInfo?.remoteAddress.address}: already paired');
        await _reply(r, 409);
        return;
      }
      final remote = r.connectionInfo?.remoteAddress.address ?? '';
      final ip = remote.startsWith('::ffff:') ? remote.substring(7) : remote;
      final sock = await r.response.detachSocket(writeHeaders: false);
      try {
        sock.setOption(SocketOption.tcpNoDelay, true);
      } catch (_) {}
      sock.add(ascii.encode('HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n'
          'Sec-WebSocket-Accept: ${wsAcceptKey(wsKey.trim())}\r\n\r\n'));
      await sock.flush();
      final ws = WebSocket.fromUpgradedSocket(sock, serverSide: true);
      ws.pingInterval = null; // app-level ping/pong only
      onPeer?.call(ws, ip);
    } catch (e, st) {
      onLog?.call(LogLevel.error, 'ws-server', 'Upgrade failed: $e', st);
      try {
        r.response.close();
      } catch (_) {}
    }
  }
}
