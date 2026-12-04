import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'dart:math' as math;

import 'package:crypto/crypto.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

import '../services/app_log.dart';

const _wsGuid = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

String wsAcceptKey(String key) => base64.encode(sha1.convert(utf8.encode(key + _wsGuid)).bytes);

/// WebSocket control server. HTTP upgrade done by hand (exactly like the desktop's ControlServer),
/// framing by dart:io. Accepts at most one peer.
class ControlServer {
  HttpServer? _server;
  String key = '';
  bool Function() hasSession = () => false;
  /// Absolute path of the shared folder; `/stream` only ever serves files inside it.
  String Function() shareRoot = () => '';

  /// Reports each `/stream` request starting (true) and ending (false).
  void Function(bool active)? onStream;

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

  /// `GET|HEAD /stream?key=<pass>&path=<ftp path>` - serves a file with HTTP Range support so the
  /// other device can play a video without downloading it first.
  Future<void> _stream(HttpRequest r) async {
    final res = r.response;
    Future<void> fail(int code, [Map<String, String> headers = const {}]) async {
      try {
        res.statusCode = code;
        headers.forEach(res.headers.set);
        res.contentLength = 0;
        await res.close();
      } catch (_) {}
    }

    onStream?.call(true);
    try {
      if (r.method != 'GET' && r.method != 'HEAD') return await fail(405);
      final q = r.uri.queryParameters;
      if (q['key'] != key) return await fail(401);
      final rel = (q['path'] ?? '').replaceAll('\\', '/');
      if (rel.split('/').any((s) => s.startsWith('.'))) return await fail(403); // blocks '..' and hidden files
      final root = p.normalize(p.absolute(shareRoot()));
      final file = File(p.normalize(p.join(root, rel.replaceAll(RegExp(r'^/+'), ''))));
      if (root.isEmpty || !p.isWithin(root, file.path) || !await file.exists()) return await fail(404);

      final len = await file.length();
      var start = 0, end = len - 1;
      var partial = false;
      final m = RegExp(r'bytes=(\d*)-(\d*)').firstMatch(r.headers.value('range') ?? '');
      if (m != null) {
        final a = m[1]!, b = m[2]!;
        if (a.isEmpty && b.isNotEmpty) {
          start = math.max(0, len - int.parse(b)); // bytes=-N : the last N bytes
        } else if (a.isNotEmpty) {
          start = int.parse(a);
          if (b.isNotEmpty) end = math.min(int.parse(b), len - 1);
        }
        if (start >= len || start > end) return await fail(416, {'content-range': 'bytes */$len'});
        partial = true;
      }
      res.statusCode = partial ? 206 : 200;
      res.headers.set('content-type', lookupMimeType(file.path) ?? 'application/octet-stream');
      res.headers.set('accept-ranges', 'bytes');
      if (partial) res.headers.set('content-range', 'bytes $start-$end/$len');
      res.contentLength = len == 0 ? 0 : end - start + 1;
      if (r.method == 'GET' && len > 0) await res.addStream(file.openRead(start, end + 1));
      await res.close();
    } catch (_) {
      // the player closed the connection (seek / stop): nothing to report
      try {
        await res.close();
      } catch (_) {}
    } finally {
      onStream?.call(false);
    }
  }

  Future<void> _handle(HttpRequest r) async {
    if (r.uri.path == '/stream') return _stream(r);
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
