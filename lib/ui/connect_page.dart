import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Colors;

import '../app_state.dart';
import '../protocol/connection_info.dart';
import '../services/app_log.dart';
import '../services/platform_services.dart';
import 'ios.dart';

enum _Phase { connecting, success, failed }

/// Full-screen pairing progress: keys fly between the two devices while connecting, then either a
/// success tick or an error screen that suggests restarting the app and trying again.
class ConnectPage extends StatefulWidget {
  final AppState app;
  final ConnectionInfo info;
  const ConnectPage({super.key, required this.app, required this.info});
  @override
  State<ConnectPage> createState() => _ConnectPageState();
}

class _ConnectPageState extends State<ConnectPage> with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(vsync: this, duration: const Duration(milliseconds: 2400))..repeat();
  _Phase _phase = _Phase.connecting;
  String _error = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _run());
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  Future<void> _run() async {
    setState(() {
      _phase = _Phase.connecting;
      _error = '';
    });
    if (!_anim.isAnimating) _anim.repeat();
    try {
      await widget.app.connect(widget.info);
      if (!mounted) return;
      _anim.stop();
      setState(() => _phase = _Phase.success);
      Future<void>.delayed(const Duration(milliseconds: 900), () {
        if (mounted) Navigator.of(context).pop(true);
      });
    } catch (e, st) {
      appLog.error('pairing', e, st, 'Connect failed');
      PlatformServices.instance.hapticError();
      if (!mounted) return;
      _anim.stop();
      setState(() {
        _phase = _Phase.failed;
        _error = e.toString();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return PopScope(
      canPop: _phase != _Phase.connecting,
      child: CupertinoPageScaffold(
        backgroundColor: ios.bg,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 300),
              child: switch (_phase) {
                _Phase.connecting => _connecting(ios),
                _Phase.success => _success(ios),
                _Phase.failed => _failed(ios),
              },
            ),
          ),
        ),
      ),
    );
  }

  // ---- connecting: keys travelling both ways -----------------------------------------------

  Widget _connecting(Ios ios) {
    return Column(key: const ValueKey('connecting'), mainAxisAlignment: MainAxisAlignment.center, children: [
      SizedBox(
        height: 150,
        child: LayoutBuilder(builder: (context, box) {
          const edge = 64.0; // keep the keys between the two device badges
          final w = box.maxWidth;
          return AnimatedBuilder(
            animation: _anim,
            builder: (_, _) {
              final keys = <Widget>[];
              for (var i = 0; i < 3; i++) {
                final t = (_anim.value + i / 3) % 1;
                final fade = math.sin(math.pi * t);
                keys.add(Positioned(left: edge + (w - 2 * edge - 28) * t, top: 34 + math.sin(t * math.pi * 2) * 4, child: Opacity(opacity: fade, child: const Text('🔑', style: TextStyle(fontSize: 28)))));
                final r = 1 - t;
                keys.add(Positioned(left: edge + (w - 2 * edge - 28) * r, top: 88 + math.sin(t * math.pi * 2) * 4, child: Opacity(opacity: fade, child: Transform.flip(flipX: true, child: const Text('🗝️', style: TextStyle(fontSize: 28))))));
              }
              return Stack(children: [
                Positioned(left: 0, top: 41, child: _device(ios, CupertinoIcons.device_phone_portrait)),
                Positioned(right: 0, top: 41, child: _device(ios, CupertinoIcons.device_laptop)),
                ...keys,
              ]);
            },
          );
        }),
      ),
      const SizedBox(height: 24),
      Text('Pairing devices', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: ios.label)),
      const SizedBox(height: 8),
      ListenableBuilder(
        listenable: widget.app,
        builder: (_, _) {
          final s = widget.app.pairingStatus;
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            child: Text(s.isEmpty ? 'Connecting…' : s, key: ValueKey(s), textAlign: TextAlign.center, style: TextStyle(fontSize: 16, color: ios.secondary)),
          );
        },
      ),
    ]);
  }

  Widget _device(Ios ios, IconData icon) => Container(
        width: 68,
        height: 68,
        decoration: BoxDecoration(color: ios.card, borderRadius: BorderRadius.circular(20), border: Border.all(color: ios.separator, width: Ios.hairline)),
        child: Icon(icon, size: 36, color: ios.blue),
      );

  // ---- success -----------------------------------------------------------------------------

  Widget _success(Ios ios) {
    final name = widget.app.peerName;
    return Column(key: const ValueKey('success'), mainAxisAlignment: MainAxisAlignment.center, children: [
      TweenAnimationBuilder<double>(
        tween: Tween(begin: 0.4, end: 1),
        duration: const Duration(milliseconds: 450),
        curve: Curves.easeOutBack,
        builder: (_, v, child) => Transform.scale(scale: v, child: child),
        child: Container(
          width: 120,
          height: 120,
          decoration: BoxDecoration(color: ios.green, shape: BoxShape.circle),
          child: const Icon(CupertinoIcons.checkmark_alt, color: Colors.white, size: 70),
        ),
      ),
      const SizedBox(height: 22),
      Text('Connected', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: ios.label)),
      if (name.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 6), child: Text(name, style: TextStyle(fontSize: 16, color: ios.secondary))),
    ]);
  }

  // ---- failure -----------------------------------------------------------------------------

  Widget _failed(Ios ios) {
    return Column(key: const ValueKey('failed'), mainAxisAlignment: MainAxisAlignment.center, children: [
      Container(
        width: 120,
        height: 120,
        decoration: BoxDecoration(color: ios.orange.withValues(alpha: 0.16), shape: BoxShape.circle),
        child: Icon(CupertinoIcons.arrow_2_circlepath, color: ios.orange, size: 64),
      ),
      const SizedBox(height: 22),
      Text('Couldn\'t connect', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: ios.label)),
      const SizedBox(height: 10),
      Text(
        'Please close WarpFTP completely on both devices, open it again and reconnect.',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 16, color: ios.secondary),
      ),
      const SizedBox(height: 16),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: ios.card, borderRadius: BorderRadius.circular(12)),
        child: Text(_error, textAlign: TextAlign.center, style: TextStyle(fontSize: 13, color: ios.tertiary)),
      ),
      const SizedBox(height: 24),
      SizedBox(width: double.infinity, child: IosButton(label: 'Try Again', icon: CupertinoIcons.refresh, onPressed: _run)),
      const SizedBox(height: 8),
      SizedBox(width: double.infinity, child: IosButton(label: 'Close', tinted: true, onPressed: () => Navigator.of(context).pop(false))),
    ]);
  }
}
