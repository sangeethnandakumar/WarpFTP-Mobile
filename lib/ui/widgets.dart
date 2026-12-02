import 'dart:math';

import 'package:flutter/material.dart';

import '../core/format.dart';

/// Slim fully-rounded progress bar. The fill glides to each new value; [marquee] shows a gliding segment.
class SmoothProgressBar extends StatefulWidget {
  final double value; // 0..1
  final bool marquee;
  final Color color;
  final double height;
  const SmoothProgressBar({super.key, required this.value, required this.color, this.marquee = false, this.height = 6});

  @override
  State<SmoothProgressBar> createState() => _SmoothProgressBarState();
}

class _SmoothProgressBarState extends State<SmoothProgressBar> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1300));

  @override
  void initState() {
    super.initState();
    if (widget.marquee) _c.repeat();
  }

  @override
  void didUpdateWidget(SmoothProgressBar old) {
    super.didUpdateWidget(old);
    if (widget.marquee && !_c.isAnimating) _c.repeat();
    if (!widget.marquee && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final track = Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.10);
    return RepaintBoundary(
      child: SizedBox(
        height: widget.height,
        child: widget.marquee
            ? AnimatedBuilder(
                animation: _c,
                builder: (_, __) => CustomPaint(
                    painter: _BarPainter(track: track, color: widget.color, value: 0, marquee: true, t: _c.value),
                    size: Size.infinite),
              )
            : TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: widget.value.clamp(0.0, 1.0)),
                duration: const Duration(milliseconds: 600),
                curve: Curves.easeOut,
                builder: (_, v, __) => CustomPaint(
                    painter: _BarPainter(track: track, color: widget.color, value: v, marquee: false, t: 0),
                    size: Size.infinite),
              ),
      ),
    );
  }
}

class _BarPainter extends CustomPainter {
  final Color track, color;
  final double value, t;
  final bool marquee;
  _BarPainter({required this.track, required this.color, required this.value, required this.marquee, required this.t});

  @override
  void paint(Canvas canvas, Size s) {
    final r = Radius.circular(s.height / 2);
    canvas.drawRRect(RRect.fromRectAndRadius(Offset.zero & s, r), Paint()..color = track);
    canvas.save();
    canvas.clipRRect(RRect.fromRectAndRadius(Offset.zero & s, r));
    if (marquee) {
      final w = s.width * 0.32;
      final x = -w + (s.width + w) * Curves.easeInOut.transform(t);
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, 0, w, s.height), r), Paint()..color = color);
    } else if (value > 0) {
      final w = max(s.height, s.width * value);
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(0, 0, w, s.height), r), Paint()..color = color);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_BarPainter o) => o.value != value || o.t != t || o.color != color || o.marquee != marquee || o.track != track;
}

/// Windows "copy dialog" style live speed graph: grid, filled area, line, peak/low labels.
class SpeedGraph extends StatefulWidget {
  final List<double> samples; // bytes/s, newest last
  const SpeedGraph({super.key, required this.samples});

  @override
  State<SpeedGraph> createState() => _SpeedGraphState();
}

class _SpeedGraphState extends State<SpeedGraph> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 600), value: 1);
  int _lastCount = 0;

  @override
  void didUpdateWidget(SpeedGraph old) {
    super.didUpdateWidget(old);
    final n = widget.samples.length;
    if (n != _lastCount || (n > 0 && widget.samples.last != old.samples.lastOrNull)) {
      _lastCount = n;
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const green = Color(0xFF2ECC71);
    return RepaintBoundary(
      child: Container(
        height: 64,
        margin: const EdgeInsets.only(top: 10),
        decoration: BoxDecoration(
          color: green.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: green.withValues(alpha: 0.55)),
        ),
        clipBehavior: Clip.antiAlias,
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, __) => CustomPaint(
            painter: _GraphPainter(widget.samples, Curves.easeOut.transform(_c.value), green, green.withValues(alpha: 0.22), green.withValues(alpha: 0.95)),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _GraphPainter extends CustomPainter {
  final List<double> s;
  final double t;
  final Color green, grid, text;
  _GraphPainter(this.s, this.t, this.green, this.grid, this.text);

  @override
  void paint(Canvas canvas, Size size) {
    final gp = Paint()
      ..color = grid
      ..strokeWidth = 1;
    for (var i = 1; i <= 4; i++) {
      final y = size.height * i / 5;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), gp);
    }
    for (double x = 24; x < size.width; x += 24) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), gp);
    }
    if (s.length < 2) return;
    final mx = s.reduce(max), mn = s.reduce(min);
    final zoom = mn > mx * 0.5;
    // zoomed: show the fluctuation range with headroom so a steady line sits mid-graph (Windows copy dialog look)
    final r = max(mx - mn, mx * 0.04);
    final lo = zoom ? max(0.0, mn - r * 0.6) : 0.0;
    final hi = zoom ? mx + r * 0.6 : mx;
    final range = max(hi - lo, 1.0);
    const slots = 89; // 90 samples
    const pad = 6.0;
    double yOf(double v) => pad + (size.height - pad * 2) * (1 - (v - lo) / range);
    final n = s.length;
    final pts = <Offset>[];
    for (var i = 0; i < n; i++) {
      double x;
      if (n < 90) {
        x = size.width * i / slots; // grows from the left while filling
      } else {
        final fromRight = (n - 1 - i) + (1 - t); // full: slides left as new samples arrive
        x = size.width * (1 - fromRight / slots);
      }
      pts.add(Offset(x, yOf(s[i])));
    }
    final line = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (var i = 1; i < pts.length; i++) {
      line.lineTo(pts[i].dx, pts[i].dy);
    }
    final area = Path.from(line)
      ..lineTo(pts.last.dx, size.height)
      ..lineTo(pts.first.dx, size.height)
      ..close();
    canvas.drawPath(area, Paint()..color = green.withValues(alpha: 0.30));
    canvas.drawPath(
        line,
        Paint()
          ..color = green
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..strokeJoin = StrokeJoin.round);
    _label(canvas, size, 'Peak ${formatSpeed(mx)}', true);
    _label(canvas, size, 'Low ${formatSpeed(mn)}${zoom ? ' (zoomed)' : ''}', false);
  }

  void _label(Canvas c, Size size, String t, bool top) {
    final tp = TextPainter(
      text: TextSpan(text: t, style: TextStyle(fontSize: 10, color: text, fontWeight: FontWeight.w500)),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(c, Offset(size.width - tp.width - 6, top ? 3 : size.height - tp.height - 3));
  }

  @override
  bool shouldRepaint(_GraphPainter o) => true;
}

/// A pulsing status dot with a halo (green when active).
class PulseDot extends StatefulWidget {
  final bool active;
  final Color color;
  final double size;
  const PulseDot({super.key, required this.active, this.color = const Color(0xFF2ECC71), this.size = 10});

  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1600))..repeat();
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final grey = Theme.of(context).colorScheme.outline;
    return SizedBox(
      width: widget.size * 2.4,
      height: widget.size * 2.4,
      child: AnimatedBuilder(
        animation: _c,
        builder: (_, __) => CustomPaint(painter: _DotPainter(widget.active, widget.active ? widget.color : grey, _c.value, widget.size)),
      ),
    );
  }
}

class _DotPainter extends CustomPainter {
  final bool active;
  final Color color;
  final double t, d;
  _DotPainter(this.active, this.color, this.t, this.d);
  @override
  void paint(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    if (active) {
      canvas.drawCircle(c, d / 2 + (s.width / 2 - d / 2) * t, Paint()..color = color.withValues(alpha: 0.35 * (1 - t)));
    }
    canvas.drawCircle(c, d / 2, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_DotPainter o) => true;
}
