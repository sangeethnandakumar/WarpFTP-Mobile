import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../protocol/connection_info.dart';
import '../services/app_log.dart';
import '../services/platform_services.dart';

/// In-app QR scanner with a viewfinder. Pops with the code text on a valid WarpFTP code.
class ScanPage extends StatefulWidget {
  const ScanPage({super.key});
  @override
  State<ScanPage> createState() => _ScanPageState();
}

class _ScanPageState extends State<ScanPage> with SingleTickerProviderStateMixin {
  late final MobileScannerController _ctl = MobileScannerController(formats: const [BarcodeFormat.qrCode]);
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 1800))..repeat(reverse: true);
  bool _done = false;
  String _hint = 'Point at the QR code on the other device';
  DateTime _lastHint = DateTime.fromMillisecondsSinceEpoch(0);

  bool get _supported => Platform.isAndroid || Platform.isIOS;

  @override
  void dispose() {
    if (_supported) _ctl.dispose();
    _anim.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture cap) {
    if (_done) return;
    for (final b in cap.barcodes) {
      final v = b.rawValue;
      if (v == null) continue;
      if (ConnectionInfo.tryDecode(v) != null) {
        _done = true;
        PlatformServices.instance.hapticSuccess();
        setState(() => _hint = 'Got it!');
        Future<void>.delayed(const Duration(milliseconds: 350), () {
          if (mounted) Navigator.of(context).pop(v);
        });
        return;
      }
    }
    final now = DateTime.now();
    if (now.difference(_lastHint) > const Duration(seconds: 2)) {
      _lastHint = now;
      setState(() => _hint = 'That\'s not a WarpFTP code - keep looking');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(backgroundColor: Colors.transparent, foregroundColor: Colors.white, title: const Text('Scan to pair')),
      extendBodyBehindAppBar: true,
      body: !_supported
          ? const Center(child: Padding(padding: EdgeInsets.all(32), child: Text('QR scanning needs a phone camera. Use "Paste & connect" on this device.', style: TextStyle(color: Colors.white), textAlign: TextAlign.center)))
          : Stack(fit: StackFit.expand, children: [
              MobileScanner(
                controller: _ctl,
                onDetect: _onDetect,
                errorBuilder: (c, e) {
                  appLog.error('camera', e.errorDetails?.message ?? e.errorCode.name, StackTrace.current, 'Scanner error (${e.errorCode.name})');
                  return Center(
                    child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text('Camera unavailable (${e.errorCode.name}). Check the camera permission in Settings.', style: const TextStyle(color: Colors.white), textAlign: TextAlign.center)));
                },
              ),
              LayoutBuilder(builder: (c, box) {
                final side = box.maxWidth * 0.68;
                final rect = Rect.fromCenter(center: Offset(box.maxWidth / 2, box.maxHeight * 0.42), width: side, height: side);
                return AnimatedBuilder(
                    animation: _anim,
                    builder: (_, __) => CustomPaint(painter: _FinderPainter(rect, _anim.value, _done), size: Size.infinite));
              }),
              Positioned(
                left: 24,
                right: 24,
                bottom: 70,
                child: Text(_hint, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.w600)),
              ),
              Positioned(
                bottom: 18,
                left: 0,
                right: 0,
                child: Center(child: IconButton.filledTonal(onPressed: () => _ctl.toggleTorch(), icon: const Icon(Icons.flashlight_on_rounded))),
              ),
            ]),
    );
  }
}

class _FinderPainter extends CustomPainter {
  final Rect r;
  final double t;
  final bool ok;
  _FinderPainter(this.r, this.t, this.ok);
  @override
  void paint(Canvas canvas, Size size) {
    final dim = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(RRect.fromRectAndRadius(r, const Radius.circular(24)))
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(dim, Paint()..color = Colors.black54);
    final c = ok ? const Color(0xFF2ECC71) : Colors.white;
    final p = Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..strokeCap = StrokeCap.round;
    const l = 36.0;
    for (final (dx, dy, sx, sy) in [(r.left, r.top, 1.0, 1.0), (r.right, r.top, -1.0, 1.0), (r.left, r.bottom, 1.0, -1.0), (r.right, r.bottom, -1.0, -1.0)]) {
      canvas.drawPath(
          Path()
            ..moveTo(dx, dy + sy * l)
            ..lineTo(dx, dy)
            ..lineTo(dx + sx * l, dy),
          p);
    }
    if (!ok) {
      final y = r.top + r.height * t;
      canvas.drawLine(Offset(r.left + 12, y), Offset(r.right - 12, y), Paint()..color = c.withValues(alpha: 0.7)..strokeWidth = 2);
    }
  }

  @override
  bool shouldRepaint(_FinderPainter o) => true;
}
