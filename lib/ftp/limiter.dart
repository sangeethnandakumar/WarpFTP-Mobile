import 'dart:io';
import 'dart:typed_data';

/// Token-bucket speed limiter (bytes per second). 0 = unlimited.
class RateLimiter {
  final int bytesPerSec;
  final Stopwatch _sw = Stopwatch()..start();
  double _allowance;
  int _lastUs = 0;
  RateLimiter(this.bytesPerSec) : _allowance = bytesPerSec * 0.2;

  bool get unlimited => bytesPerSec <= 0;

  /// Waits as long as needed so that [n] more bytes keep the average under the cap.
  Future<void> take(int n) async {
    if (unlimited) return;
    final now = _sw.elapsedMicroseconds;
    _allowance += (now - _lastUs) / 1e6 * bytesPerSec;
    _lastUs = now;
    if (_allowance > bytesPerSec * 0.2) _allowance = bytesPerSec * 0.2; // 0.2s burst keeps speed steady
    _allowance -= n;
    if (_allowance < 0) {
      final waitUs = (-_allowance / bytesPerSec * 1e6).ceil();
      await Future<void>.delayed(Duration(microseconds: waitUs));
    }
  }
}

/// Best-effort large socket buffers + TCP_NODELAY.
void tuneSocket(Socket s, {int buffer = 1 << 20}) {
  try {
    s.setOption(SocketOption.tcpNoDelay, true);
  } catch (_) {}
  try {
    final darwinLike = Platform.isIOS || Platform.isMacOS || Platform.isWindows;
    final solSocket = darwinLike ? 0xffff : 1;
    final soRcv = Platform.isWindows ? 0x1002 : (darwinLike ? 0x1002 : 8);
    final soSnd = Platform.isWindows ? 0x1001 : (darwinLike ? 0x1001 : 7);
    final v = Uint8List(4)..buffer.asByteData().setInt32(0, buffer, Endian.host);
    s.setRawOption(RawSocketOption(solSocket, soRcv, v));
    s.setRawOption(RawSocketOption(solSocket, soSnd, v));
  } catch (_) {}
}
