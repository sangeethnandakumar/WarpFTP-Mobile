import 'dart:ui' show FontFeature;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show SelectableText;

import '../app_state.dart';
import '../transfers/models.dart';
import 'ios.dart';
import 'widgets.dart';

class TransfersPage extends StatelessWidget {
  final AppState app;
  const TransfersPage({super.key, required this.app});

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return ListenableBuilder(
      listenable: app.hub,
      builder: (context, _) {
        final items = app.hub.items;
        final hasFinished = items.any((i) => !i.active);
        return IosPage(
          title: 'Transfers',
          trailing: CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size(32, 32),
            onPressed: hasFinished ? app.hub.clearFinished : null,
            child: Text('Clear', style: TextStyle(fontSize: 17, color: hasFinished ? ios.blue : ios.tertiary)),
          ),
          children: [
            if (items.isEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 120),
                child: Column(children: [
                  Icon(CupertinoIcons.arrow_up_arrow_down_circle, size: 64, color: ios.tertiary),
                  const SizedBox(height: 12),
                  Text('No Transfers', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700, color: ios.label)),
                  const SizedBox(height: 4),
                  Text('Send or download files from the Files tab.', style: TextStyle(fontSize: 15, color: ios.secondary)),
                ]),
              )
            else
              for (final t in items) _Entry(key: ObjectKey(t), app: app, item: t),
          ],
        );
      },
    );
  }
}

class _Entry extends StatelessWidget {
  final AppState app;
  final TransferItem item;
  const _Entry({super.key, required this.app, required this.item});
  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 350),
        curve: Curves.easeOutCubic,
        builder: (c, v, child) => Opacity(opacity: v, child: Transform.translate(offset: Offset(0, 16 * (1 - v)), child: child)),
        child: TransferCard(app: app, item: item),
      );
}

class TransferCard extends StatelessWidget {
  final AppState app;
  final TransferItem item;
  const TransferCard({super.key, required this.app, required this.item});

  Color _barColor(Ios ios) => switch (item.state) {
        TState.done => ios.green,
        TState.failed => ios.red,
        TState.paused => ios.orange,
        TState.stopped => ios.gray,
        _ => ios.blue,
      };

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return ListenableBuilder(
      listenable: item,
      builder: (context, _) {
        const figures = [FontFeature.tabularFigures()];
        final bold = TextStyle(fontWeight: FontWeight.w700, fontSize: 13, color: ios.label, fontFeatures: figures);
        final plain = TextStyle(fontSize: 13, color: ios.secondary, fontFeatures: figures);
        final hasStats = item.percentText.isNotEmpty || item.sizeText.isNotEmpty || item.speedText.isNotEmpty || item.etaText.isNotEmpty;
        final col = _barColor(ios);
        return Semantics(
          label: '${item.name}, ${item.status}, ${item.percentText}',
          child: Container(
            margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            padding: const EdgeInsets.fromLTRB(14, 12, 8, 14),
            decoration: BoxDecoration(color: ios.card, borderRadius: BorderRadius.circular(14)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Icon(item.outgoing ? CupertinoIcons.arrow_up_circle_fill : CupertinoIcons.arrow_down_circle_fill, size: 28, color: col),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16, color: ios.label)),
                    Text(item.status, style: TextStyle(fontSize: 13, color: item.state == TState.failed ? ios.red : ios.secondary)),
                  ]),
                ),
                if (item.canPause) _btn(CupertinoIcons.pause_circle, 'Pause', ios, () => app.runner.pause(item)),
                if (item.canResume) _btn(CupertinoIcons.play_circle, 'Resume', ios, () => app.runner.resume(item)),
                if (item.canRetry) _btn(CupertinoIcons.arrow_clockwise_circle, 'Retry', ios, () => app.runner.retry(item)),
                if (item.canStop) _btn(CupertinoIcons.stop_circle, 'Stop', ios, () => app.runner.stop(item)),
              ]),
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: SmoothProgressBar(value: item.percent / 100, color: col, marquee: item.busy),
              ),
              if (hasStats) ...[
                const SizedBox(height: 8),
                Wrap(spacing: 14, children: [
                  if (item.percentText.isNotEmpty) Text(item.percentText, style: bold),
                  if (item.sizeText.isNotEmpty) Text(item.sizeText, style: plain),
                  if (item.speedText.isNotEmpty) Text(item.speedText, style: bold),
                  if (item.etaText.isNotEmpty) Text(item.etaText, style: plain),
                ]),
              ],
              if (item.showGraph) Padding(padding: const EdgeInsets.only(right: 6), child: SpeedGraph(samples: item.history)),
              if (item.state == TState.failed && item.error.isNotEmpty)
                Padding(padding: const EdgeInsets.only(top: 8, right: 8), child: SelectableText(item.error, style: TextStyle(fontSize: 12, color: ios.red))),
            ]),
          ),
        );
      },
    );
  }

  Widget _btn(IconData i, String tip, Ios ios, VoidCallback f) => CupertinoButton(
        padding: EdgeInsets.zero,
        minimumSize: const Size(40, 40),
        onPressed: f,
        child: Icon(i, size: 28, color: ios.blue, semanticLabel: tip),
      );
}
