import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../app_state.dart';

class SettingsPage extends StatefulWidget {
  final AppState app;
  final ValueChanged<String> onTheme;
  const SettingsPage({super.key, required this.app, required this.onTheme});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  AppState get app => widget.app;
  late final _port = TextEditingController(text: '${app.settings.port}');
  late final _limit = TextEditingController(text: app.settings.speedLimitMbps.toString());

  @override
  void dispose() {
    _port.dispose();
    _limit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    final cs = Theme.of(context).colorScheme;
    Widget section(String t) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 20, 4, 8), child: Text(t.toUpperCase(), style: TextStyle(color: cs.primary, fontWeight: FontWeight.w700, fontSize: 12, letterSpacing: 1)));
    return SafeArea(
      bottom: false,
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 32), children: [
        Text('Settings', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700)),
        section('Appearance'),
        SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'system', label: Text('System'), icon: Icon(Icons.brightness_auto_rounded)),
            ButtonSegment(value: 'light', label: Text('Light'), icon: Icon(Icons.light_mode_rounded)),
            ButtonSegment(value: 'dark', label: Text('Dark'), icon: Icon(Icons.dark_mode_rounded)),
          ],
          selected: {s.theme},
          onSelectionChanged: (v) {
            s.theme = v.first;
            widget.onTheme(v.first);
            setState(() {});
          },
        ),
        section('Server'),
        TextField(
          controller: _port,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(labelText: 'FTP port (1024-65535)', helperText: 'Applied the next time the server starts', border: OutlineInputBorder()),
          onChanged: (v) {
            final n = int.tryParse(v);
            if (n != null && n >= 1024 && n <= 65535) s.port = n;
          },
        ),
        SwitchListTile(
          title: const Text('Start server when the app opens'),
          value: s.autoStart,
          onChanged: (v) => setState(() => s.autoStart = v),
        ),
        SwitchListTile(
          title: const Text('Keep awake while the server runs'),
          subtitle: const Text('Prevents sleep so transfers are not interrupted'),
          value: s.keepAwake,
          onChanged: (v) async {
            setState(() => s.keepAwake = v);
            try {
              if (app.serverRunning) await (v ? WakelockPlus.enable() : WakelockPlus.disable());
            } catch (_) {}
          },
        ),
        section('Speed'),
        SwitchListTile(
          title: const Text('No speed limit'),
          value: s.noSpeedLimit,
          onChanged: (v) => setState(() => s.noSpeedLimit = v),
        ),
        TextField(
          controller: _limit,
          enabled: !s.noSpeedLimit,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Limit per transfer (Mbps)', helperText: 'Each parallel transfer gets its own cap (0.1 - 10000)', border: OutlineInputBorder()),
          onChanged: (v) {
            final d = double.tryParse(v);
            if (d != null && d >= 0.1 && d <= 10000) s.speedLimitMbps = d;
          },
        ),
        section('Storage'),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.folder_rounded),
          title: const Text('Shared folder'),
          subtitle: Text(app.sharedFolder),
          trailing: TextButton(
              onPressed: Platform.isIOS
                  ? null
                  : () async {
                      try {
                        final path = await FilePicker.getDirectoryPath();
                        if (path != null) {
                          await app.changeSharedFolder(path);
                          setState(() {});
                        }
                      } catch (e) {
                        if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$e')));
                      }
                    },
              child: const Text('Change…')),
        ),
        section('Diagnostics'),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.description_outlined),
          title: const Text('Share transfer log'),
          onTap: () async {
            final text = app.logText();
            if (text.isEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('The log is empty - no failed transfers yet.')));
              return;
            }
            await SharePlus.instance.share(ShareParams(files: [XFile(app.logPath)], subject: 'WarpFTP transfer log'));
          },
        ),
        const SizedBox(height: 12),
        Center(child: Text('WarpFTP · protocol v1', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12))),
      ]),
    );
  }
}
