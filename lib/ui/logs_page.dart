import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/app_log.dart';

/// Live log viewer: select any text, or copy everything / errors only.
class LogsPage extends StatefulWidget {
  const LogsPage({super.key});
  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  bool _errorsOnly = false;
  bool _follow = true;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Color _color(LogLevel l, ColorScheme cs) => switch (l) {
        LogLevel.error => cs.error,
        LogLevel.warn => const Color(0xFFFFA726),
        LogLevel.info => cs.onSurfaceVariant,
      };

  void _copy(String text, String what) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('$what copied'), behavior: SnackBarBehavior.floating));
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return SafeArea(
      bottom: false,
      child: ListenableBuilder(
        listenable: appLog,
        builder: (context, _) {
          final list = appLog.entries.where((e) => !_errorsOnly || e.level != LogLevel.info).toList();
          if (_follow) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
            });
          }
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 8, 4),
              child: Row(children: [
                Expanded(child: Text('Logs', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700))),
                IconButton(tooltip: 'Copy all', onPressed: () => _copy(appLog.export(errorsOnly: _errorsOnly), 'Logs'), icon: const Icon(Icons.copy_all_rounded)),
                IconButton(tooltip: 'Clear', onPressed: appLog.clear, icon: const Icon(Icons.delete_sweep_outlined)),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(spacing: 8, children: [
                FilterChip(label: const Text('Errors & warnings only'), selected: _errorsOnly, onSelected: (v) => setState(() => _errorsOnly = v)),
                FilterChip(label: const Text('Follow live'), selected: _follow, onSelected: (v) => setState(() => _follow = v)),
              ]),
            ),
            const SizedBox(height: 6),
            Expanded(
              child: list.isEmpty
                  ? Center(child: Text('Nothing logged yet', style: TextStyle(color: cs.onSurfaceVariant)))
                  : SelectionArea(
                      child: ListView.builder(
                        controller: _scroll,
                        padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                        itemCount: list.length,
                        itemBuilder: (c, i) {
                          final e = list[i];
                          final col = _color(e.level, cs);
                          return Container(
                            margin: const EdgeInsets.only(bottom: 6),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: col.withValues(alpha: 0.07),
                              borderRadius: BorderRadius.circular(8),
                              border: Border(left: BorderSide(color: col, width: 3)),
                            ),
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text('${e.timeText}  ${e.level.name.toUpperCase()}  ${e.tag}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: col, fontFamily: 'monospace')),
                              const SizedBox(height: 3),
                              Text(e.message, style: const TextStyle(fontSize: 12.5, fontFamily: 'monospace')),
                              if (e.stack != null && e.stack!.trim().isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(e.stack!, style: TextStyle(fontSize: 11, fontFamily: 'monospace', color: cs.onSurfaceVariant)),
                              ],
                            ]),
                          );
                        },
                      ),
                    ),
            ),
          ]);
        },
      ),
    );
  }
}
