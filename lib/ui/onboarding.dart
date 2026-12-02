import 'package:flutter/material.dart';

class Onboarding extends StatefulWidget {
  final VoidCallback onDone;
  const Onboarding({super.key, required this.onDone});
  @override
  State<Onboarding> createState() => _OnboardingState();
}

class _OnboardingState extends State<Onboarding> {
  final _ctl = PageController();
  int _i = 0;

  static const _slides = [
    (Icons.bolt_rounded, 'Move files at Wi-Fi speed', 'WarpFTP pairs your phone with your PC or another phone and sends files directly. No cloud, no cables.'),
    (Icons.wifi_rounded, 'Same Wi-Fi, nothing else', 'Both devices need to be on the same network. Allow Local Network access when asked (iPhone) so they can find each other.'),
    (Icons.qr_code_scanner_rounded, 'Scan to pair', 'Open WarpFTP on the other device and scan its QR code. The camera is only used to read that code.'),
  ];

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      body: SafeArea(
        child: Column(children: [
          Align(alignment: Alignment.centerRight, child: TextButton(onPressed: widget.onDone, child: const Text('Skip'))),
          Expanded(
            child: PageView.builder(
              controller: _ctl,
              itemCount: _slides.length,
              onPageChanged: (i) => setState(() => _i = i),
              itemBuilder: (_, i) {
                final s = _slides[i];
                return Padding(
                  padding: const EdgeInsets.all(32),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Container(
                      width: 160,
                      height: 160,
                      decoration: BoxDecoration(shape: BoxShape.circle, gradient: LinearGradient(colors: [cs.primary, cs.tertiary], begin: Alignment.topLeft, end: Alignment.bottomRight)),
                      child: Icon(s.$1, size: 84, color: Colors.white),
                    ),
                    const SizedBox(height: 36),
                    Text(s.$2, textAlign: TextAlign.center, style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
                    const SizedBox(height: 12),
                    Text(s.$3, textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant, fontSize: 16, height: 1.4)),
                  ]),
                );
              },
            ),
          ),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            for (var i = 0; i < _slides.length; i++)
              AnimatedContainer(
                duration: const Duration(milliseconds: 250),
                margin: const EdgeInsets.all(4),
                width: i == _i ? 22 : 8,
                height: 8,
                decoration: BoxDecoration(color: i == _i ? cs.primary : cs.outlineVariant, borderRadius: BorderRadius.circular(4)),
              ),
          ]),
          Padding(
            padding: const EdgeInsets.all(24),
            child: FilledButton(
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(54), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
              onPressed: () => _i == _slides.length - 1 ? widget.onDone() : _ctl.nextPage(duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic),
              child: Text(_i == _slides.length - 1 ? 'Get started' : 'Next'),
            ),
          ),
        ]),
      ),
    );
  }
}
