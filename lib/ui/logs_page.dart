import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show ScaffoldMessenger, SelectionArea, SnackBar, SnackBarBehavior;
import 'package:flutter/services.dart';

import '../services/app_log.dart';
import 'ios.dart';

/// Live log viewer: select any text, or copy everything / errors only.
class LogsPage extends StatefulWidget {
  const LogsPage({super.key});
  @override
  State<LogsPage> createState() => _LogsPageState();
}

class _LogsPageState extends State<LogsPage> {
  bool _errorsOnly = false;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Color _color(LogLevel l, Ios ios) => switch (l) {
        LogLevel.error => ios.red,
        LogLevel.warn => ios.orange,
        LogLevel.info => ios.secondary,
      };

  void _copy() {
    Clipboard.setData(ClipboardData(text: appLog.export(errorsOnly: _errorsOnly)));
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('Logs copied'), behavior: SnackBarBehavior.floating));
  }

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return ListenableBuilder(
      listenable: appLog,
      builder: (context, _) {
        final list = appLog.entries.where((e) => !_errorsOnly || e.level != LogLevel.info).toList().reversed.toList(); // newest first
        return IosPage(
          title: 'Logs',
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            CupertinoButton(padding: EdgeInsets.zero, minimumSize: const Size(34, 34), onPressed: _copy, child: const Icon(CupertinoIcons.doc_on_doc)),
            CupertinoButton(padding: EdgeInsets.zero, minimumSize: const Size(34, 34), onPressed: appLog.clear, child: Icon(CupertinoIcons.trash, color: ios.red)),
          ]),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: SizedBox(
                width: double.infinity,
                child: CupertinoSlidingSegmentedControl<bool>(
                  groupValue: _errorsOnly,
                  children: const {false: Text('All'), true: Text('Errors & Warnings')},
                  onValueChanged: (v) => setState(() => _errorsOnly = v ?? false),
                ),
              ),
            ),
            if (list.isEmpty)
              Padding(padding: const EdgeInsets.only(top: 80), child: Center(child: Text('Nothing logged yet', style: TextStyle(color: ios.secondary, fontSize: 17))))
            else
              SelectionArea(
                child: Column(children: [
                  for (final e in list)
                    Container(
                      margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(color: ios.card, borderRadius: BorderRadius.circular(12), border: Border(left: BorderSide(color: _color(e.level, ios), width: 3))),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('${e.timeText}  ${e.level.name.toUpperCase()}  ${e.tag}', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: _color(e.level, ios), fontFamily: 'Menlo', fontFamilyFallback: const ['Consolas', 'monospace'])),
                        const SizedBox(height: 4),
                        Text(e.message, style: TextStyle(fontSize: 12.5, color: ios.label, fontFamily: 'Menlo', fontFamilyFallback: const ['Consolas', 'monospace'])),
                        if (e.stack != null && e.stack!.trim().isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(e.stack!, style: TextStyle(fontSize: 11, color: ios.secondary, fontFamily: 'Menlo', fontFamilyFallback: const ['Consolas', 'monospace'])),
                        ],
                      ]),
                    ),
                ]),
              ),
          ],
        );
      },
    );
  }
}
