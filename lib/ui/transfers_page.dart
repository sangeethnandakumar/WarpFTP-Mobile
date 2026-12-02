import 'dart:ui' show FontFeature;

import 'package:flutter/material.dart';

import '../app_state.dart';
import '../transfers/models.dart';
import 'widgets.dart';

class TransfersPage extends StatelessWidget {
  final AppState app;
  const TransfersPage({super.key, required this.app});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: app.hub,
      builder: (context, _) {
        final items = app.hub.items;
        final hasFinished = items.any((i) => !i.active);
        return SafeArea(
          bottom: false,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
                child: Row(children: [
                  Expanded(child: Text('Transfers', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700))),
                  TextButton.icon(
                    onPressed: hasFinished ? app.hub.clearFinished : null,
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: const Text('Clear finished'),
                  ),
                ]),
              ),
              Expanded(
                child: items.isEmpty
                    ? Center(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(Icons.swap_vert_circle_outlined, size: 72, color: cs.primary.withValues(alpha: 0.5)),
                          const SizedBox(height: 12),
                          Text('No transfers yet', style: Theme.of(context).textTheme.titleMedium),
                          const SizedBox(height: 4),
                          Text('Send or download files from the Files tab.', style: TextStyle(color: cs.onSurfaceVariant)),
                        ]),
                      )
                    : ListView.builder(
                        padding: const EdgeInsets.fromLTRB(12, 0, 12, 24),
                        itemCount: items.length,
                        itemBuilder: (c, i) => _Entry(key: ObjectKey(items[i]), app: app, item: items[i]),
                      ),
              ),
            ],
          ),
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

  Color _barColor(ColorScheme cs) => switch (item.state) {
        TState.done => const Color(0xFF2ECC71),
        TState.failed => const Color(0xFFE53935),
        TState.paused => const Color(0xFFFFA726),
        TState.stopped => const Color(0xFF909090),
        _ => cs.primary,
      };

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: item,
      builder: (context, _) {
        const bold = TextStyle(fontWeight: FontWeight.w700, fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]);
        final plain = TextStyle(fontSize: 12, color: cs.onSurfaceVariant, fontFeatures: const [FontFeature.tabularFigures()]);
        final hasStats = item.percentText.isNotEmpty || item.sizeText.isNotEmpty || item.speedText.isNotEmpty || item.etaText.isNotEmpty;
        final stats = Wrap(spacing: 14, children: [
          if (item.percentText.isNotEmpty) Text(item.percentText, style: bold),
          if (item.sizeText.isNotEmpty) Text(item.sizeText, style: plain),
          if (item.speedText.isNotEmpty) Text(item.speedText, style: bold),
          if (item.etaText.isNotEmpty) Text(item.etaText, style: plain),
        ]);
        final marquee = item.busy || (item.indeterminate && item.state == TState.running && item.total == 0 && !item.isMirror && false);
        return Semantics(
          label: '${item.name}, ${item.status}, ${item.percentText}',
          child: Card(
            margin: const EdgeInsets.symmetric(vertical: 5),
            elevation: 0,
            color: cs.surfaceContainerHigh.withValues(alpha: 0.6),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.5))),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 8, 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Icon(item.outgoing ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 20, color: cs.onSurface),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Row(children: [
                      Flexible(child: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
                      const SizedBox(width: 8),
                      Text(item.status, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                    ]),
                  ),
                  if (item.canPause) _btn(Icons.pause_rounded, 'Pause', () => app.runner.pause(item)),
                  if (item.canResume) _btn(Icons.play_arrow_rounded, 'Resume', () => app.runner.resume(item)),
                  if (item.canStop) _btn(Icons.stop_rounded, 'Stop', () => app.runner.stop(item)),
                  if (item.canRetry) _btn(Icons.refresh_rounded, 'Retry', () => app.runner.retry(item)),
                ]),
                const SizedBox(height: 8),
                SmoothProgressBar(value: item.percent / 100, color: _barColor(cs), marquee: marquee),
                if (hasStats) ...[
                  const SizedBox(height: 8),
                  stats,
                ],
                if (item.showGraph) SpeedGraph(samples: item.history),
                if (item.state == TState.failed && item.error.isNotEmpty)
                  Padding(padding: const EdgeInsets.only(top: 6, right: 8), child: SelectableText(item.error, style: TextStyle(fontSize: 12, color: cs.error))),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _btn(IconData i, String tip, VoidCallback f) => Padding(
        padding: const EdgeInsets.only(left: 6),
        child: IconButton.outlined(
          onPressed: f,
          icon: Icon(i, size: 18),
          tooltip: tip,
          style: IconButton.styleFrom(minimumSize: const Size(44, 36), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6))),
        ),
      );
}
