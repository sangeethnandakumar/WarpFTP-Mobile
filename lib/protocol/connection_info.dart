import 'dart:convert';

/// Everything needed to pair: where the peer's FTP and WebSocket servers are.
/// Shared as base64(UTF8(JSON)); the same text is the QR code content.
class ConnectionInfo {
  final String host;
  final int port;
  final String user;
  final String pass;
  final int wsPort;
  const ConnectionInfo(this.host, this.port, this.user, this.pass, this.wsPort);

  String encode() => base64.encode(utf8.encode(jsonEncode(
      {'host': host, 'port': port, 'user': user, 'pass': pass, 'ws': wsPort})));

  static ConnectionInfo? tryDecode(String text) {
    try {
      final cleaned = text.replaceAll(RegExp(r'\s+'), '');
      final j = jsonDecode(utf8.decode(base64.decode(cleaned)));
      if (j is! Map) return null;
      final host = j['host'], port = j['port'], user = j['user'], pass = j['pass'], ws = j['ws'];
      if (host is! String || user is! String || pass is! String) return null;
      if (port is! int || ws is! int || host.isEmpty) return null;
      return ConnectionInfo(host, port, user, pass, ws);
    } catch (_) {
      return null;
    }
  }
}
