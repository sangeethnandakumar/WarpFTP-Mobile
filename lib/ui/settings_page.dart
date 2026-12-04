import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:share_plus/share_plus.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../app_state.dart';
import '../services/app_log.dart';
import 'ios.dart';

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

  Widget _field(TextEditingController c, {required ValueChanged<String> onChanged, bool enabled = true, bool decimal = false}) => SizedBox(
        width: 110,
        child: CupertinoTextField(
          controller: c,
          enabled: enabled,
          textAlign: TextAlign.end,
          decoration: null,
          keyboardType: TextInputType.numberWithOptions(decimal: decimal),
          style: TextStyle(fontSize: 17, color: enabled ? Ios.of(context).blue : Ios.of(context).tertiary),
          onChanged: onChanged,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    final ios = Ios.of(context);
    return IosPage(
      title: 'Settings',
      children: [
        IosSection(header: 'About', children: [
          IosRow(
            leading: IosIconBadge(CupertinoIcons.info, ios.blue),
            title: 'App Version',
            trailing: Text(app.appVersion.isEmpty ? '-' : app.appVersion, style: TextStyle(fontSize: 17, color: ios.secondary)),
          ),
        ]),
        IosSection(header: 'Appearance', children: [
          Padding(
            padding: const EdgeInsets.all(10),
            child: SizedBox(
              width: double.infinity,
              child: CupertinoSlidingSegmentedControl<String>(
                groupValue: s.theme,
                children: const {'system': Text('System'), 'light': Text('Light'), 'dark': Text('Dark')},
                onValueChanged: (v) {
                  if (v == null) return;
                  s.theme = v;
                  widget.onTheme(v);
                  setState(() {});
                },
              ),
            ),
          ),
        ]),
        IosSection(header: 'Server', footer: 'The port applies the next time the server starts.', children: [
          IosRow(
            leading: IosIconBadge(CupertinoIcons.number, ios.blue),
            title: 'FTP Port',
            trailing: _field(_port, onChanged: (v) {
              final n = int.tryParse(v);
              if (n != null && n >= 1024 && n <= 65535) s.port = n;
            }),
          ),
          if (!AppState.isMobile)
            IosRow(
              leading: IosIconBadge(CupertinoIcons.power, ios.green),
              title: 'Start Server on Launch',
              trailing: CupertinoSwitch(value: s.autoStart, onChanged: (v) => setState(() => s.autoStart = v)),
            ),
          IosRow(
            leading: IosIconBadge(CupertinoIcons.sun_max_fill, ios.orange),
            title: 'Keep Awake',
            subtitle: 'Stops sleep while the server runs',
            trailing: CupertinoSwitch(
              value: s.keepAwake,
              onChanged: (v) async {
                setState(() => s.keepAwake = v);
                try {
                  if (app.serverRunning) await (v ? WakelockPlus.enable() : WakelockPlus.disable());
                } catch (_) {}
              },
            ),
          ),
        ]),
        IosSection(header: 'Speed', footer: 'Each parallel transfer gets its own cap (0.1 - 10000 Mbps).', children: [
          IosRow(
            leading: IosIconBadge(CupertinoIcons.speedometer, ios.purple),
            title: 'No Speed Limit',
            trailing: CupertinoSwitch(value: s.noSpeedLimit, onChanged: (v) => setState(() => s.noSpeedLimit = v)),
          ),
          IosRow(
            title: 'Limit per Transfer (Mbps)',
            trailing: _field(_limit, enabled: !s.noSpeedLimit, decimal: true, onChanged: (v) {
              final d = double.tryParse(v);
              if (d != null && d >= 0.1 && d <= 10000) s.speedLimitMbps = d;
            }),
          ),
        ]),
        if (!AppState.isMobile) IosSection(header: 'Storage', children: [
          IosRow(
            leading: IosIconBadge(CupertinoIcons.folder_fill, ios.orange),
            title: 'Shared Folder',
            subtitle: app.sharedFolder,
            chevron: !Platform.isIOS,
            onTap: Platform.isIOS
                ? null
                : () async {
                    try {
                      final path = await FilePicker.getDirectoryPath();
                      if (path != null) {
                        await app.changeSharedFolder(path);
                        setState(() {});
                      }
                    } catch (e, st) {
                      appLog.error('settings', e, st, 'Changing shared folder failed');
                      if (context.mounted) await iosAlert(context, 'Couldn\'t change the folder', '$e');
                    }
                  },
          ),
        ]),
        IosSection(header: 'Diagnostics', children: [
          IosRow(
            leading: IosIconBadge(CupertinoIcons.doc_text, ios.gray),
            title: 'Share Transfer Log',
            chevron: true,
            onTap: () async {
              final text = app.logText();
              if (text.isEmpty) {
                await iosAlert(context, 'Log is empty', 'No failed transfers yet.');
                return;
              }
              await SharePlus.instance.share(ShareParams(files: [XFile(app.logPath)], subject: 'WarpFTP transfer log'));
            },
          ),
        ]),
        Padding(padding: const EdgeInsets.only(top: 20), child: Center(child: Text('WarpFTP · protocol v1', style: TextStyle(fontSize: 13, color: ios.secondary)))),
      ],
    );
  }
}
