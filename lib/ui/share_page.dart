import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_state.dart';
import '../protocol/connection_info.dart';
import '../services/app_log.dart';
import '../services/platform_services.dart';
import 'scan_page.dart';
import 'widgets.dart';

class SharePage extends StatefulWidget {
  final AppState app;
  const SharePage({super.key, required this.app});
  @override
  State<SharePage> createState() => _SharePageState();
}

class _SharePageState extends State<SharePage> with WidgetsBindingObserver {
  AppState get app => widget.app;
  String? _clipCode;
  String _clipDismissed = '';
  late final TextEditingController _name = TextEditingController(text: app.deviceName);
  final FocusNode _nameFocus = FocusNode();
  bool _saved = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _nameFocus.addListener(() {
      if (!_nameFocus.hasFocus) _saveName();
    });
    _checkClipboard();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _name.dispose();
    _nameFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.resumed) _checkClipboard();
  }

  Future<void> _checkClipboard() async {
    try {
      final d = await Clipboard.getData(Clipboard.kTextPlain);
      final t = d?.text?.trim() ?? '';
      final own = app.connection?.encode();
      if (t.isNotEmpty && t != own && t != _clipDismissed && ConnectionInfo.tryDecode(t) != null) {
        if (mounted) setState(() => _clipCode = t);
      } else if (mounted && _clipCode != null && ConnectionInfo.tryDecode(t) == null) {
        setState(() => _clipCode = null);
      }
    } catch (_) {}
  }

  void _saveName() {
    app.settings.deviceName = _name.text.trim();
    setState(() => _saved = true);
    Future<void>.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _saved = false);
    });
  }

  Future<void> _connect(String code) async {
    final info = ConnectionInfo.tryDecode(code);
    if (info == null) {
      _toast('That doesn\'t look like a WarpFTP code.');
      return;
    }
    setState(() => _clipCode = null);
    try {
      await app.connect(info);
    } catch (e, st) {
      appLog.error('pairing', e, st, 'Connect failed');
      PlatformServices.instance.hapticError();
      _toast(e.toString());
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), behavior: SnackBarBehavior.floating));

  Future<void> _scan() async {
    final code = await Navigator.of(context).push<String>(MaterialPageRoute(builder: (_) => const ScanPage()));
    if (code != null) await _connect(code);
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final t = d?.text?.trim() ?? '';
    if (ConnectionInfo.tryDecode(t) == null) {
      _toast('The clipboard doesn\'t hold a WarpFTP code.');
      return;
    }
    await _connect(t);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final running = app.serverRunning;
        final paired = app.isPaired;
        final starting = app.serverState == ServerState.starting || app.pairing;
        final statusText = app.pairing ? app.pairingStatus : (paired ? 'Paired with ${app.peerName}' : app.serverMessage);
        return SafeArea(
          bottom: false,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              Row(children: [
                Icon(Icons.bolt_rounded, color: cs.primary, size: 28),
                const SizedBox(width: 6),
                Text('WarpFTP', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w800)),
              ]),
              if (_clipCode != null && !paired)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: MaterialBanner(
                    backgroundColor: cs.primaryContainer.withValues(alpha: 0.5),
                    leading: const Icon(Icons.content_paste_go_rounded),
                    content: const Text('Code on your clipboard'),
                    actions: [
                      TextButton(
                          onPressed: () => setState(() {
                                _clipDismissed = _clipCode!;
                                _clipCode = null;
                              }),
                          child: const Text('Dismiss')),
                      FilledButton(onPressed: () => _connect(_clipCode!), child: const Text('Connect now')),
                    ],
                  ),
                ),
              if (app.lastEnd.isNotEmpty && !paired)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Material(
                    color: cs.errorContainer.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [Icon(Icons.link_off_rounded, color: cs.error), const SizedBox(width: 10), Expanded(child: Text(app.lastEnd))])),
                  ),
                ),
              const SizedBox(height: 16),
              _qrCard(context, running, paired, starting, statusText),
              const SizedBox(height: 16),
              if (paired)
                FilledButton.tonalIcon(onPressed: app.disconnect, icon: const Icon(Icons.link_off_rounded), label: const Text('Unpair'), style: _big)
              else ...[
                Row(children: [
                  Expanded(child: FilledButton.icon(onPressed: starting ? null : _scan, icon: const Icon(Icons.qr_code_scanner_rounded), label: const Text('Scan QR'), style: _big)),
                  const SizedBox(width: 10),
                  Expanded(child: FilledButton.tonalIcon(onPressed: starting ? null : _paste, icon: const Icon(Icons.content_paste_rounded), label: const Text('Paste & connect'), style: _big)),
                ]),
                const SizedBox(height: 10),
                Row(children: [
                  Expanded(
                      child: running
                          ? OutlinedButton.icon(onPressed: app.stopServer, icon: const Icon(Icons.stop_circle_outlined), label: const Text('Stop server'), style: _big)
                          : OutlinedButton.icon(onPressed: starting ? null : app.startServer, icon: const Icon(Icons.play_circle_outline_rounded), label: const Text('Start server'), style: _big)),
                  const SizedBox(width: 10),
                  Expanded(
                      child: OutlinedButton.icon(
                          onPressed: running
                              ? () {
                                  Clipboard.setData(ClipboardData(text: app.encodeInfo()));
                                  _toast('Connection string copied');
                                }
                              : null,
                          icon: const Icon(Icons.copy_rounded),
                          label: const Text('Copy code'),
                          style: _big)),
                ]),
              ],
              const SizedBox(height: 20),
              if (running) _infoTile(context, Icons.lan_rounded, 'Address', app.ftpUrl, copy: true),
              _infoTile(context, Icons.folder_rounded, Platform.isIOS ? 'Shared folder (Files app > WarpFTP)' : 'Shared folder', app.sharedFolder, trailing: Platform.isIOS ? null : TextButton(onPressed: _changeFolder, child: const Text('Change…'))),
              const SizedBox(height: 8),
              TextField(
                controller: _name,
                focusNode: _nameFocus,
                maxLength: 32,
                onSubmitted: (_) => _saveName(),
                decoration: InputDecoration(
                  labelText: 'This device\'s name',
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(14)),
                  suffixIcon: AnimatedOpacity(opacity: _saved ? 1 : 0, duration: const Duration(milliseconds: 250), child: const Icon(Icons.check_circle_rounded, color: Color(0xFF2ECC71))),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  ButtonStyle get _big => FilledButton.styleFrom(minimumSize: const Size(0, 52), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)));

  Future<void> _changeFolder() async {
    try {
      final path = await FilePicker.getDirectoryPath();
      if (path != null) {
        await app.changeSharedFolder(path);
      }
    } catch (e, st) {
      appLog.error('share', e, st, 'Changing shared folder failed');
      _toast(e is String ? e : 'Couldn\'t change the folder: $e');
    }
  }

  Widget _infoTile(BuildContext context, IconData icon, String title, String value, {bool copy = false, Widget? trailing}) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      color: cs.surfaceContainerHigh.withValues(alpha: 0.5),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: cs.outlineVariant.withValues(alpha: 0.4))),
      child: ListTile(
        leading: Icon(icon, color: cs.primary),
        title: Text(title, style: const TextStyle(fontSize: 12)),
        subtitle: Text(value, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 14)),
        trailing: trailing ??
            (copy
                ? IconButton(
                    icon: const Icon(Icons.copy_rounded, size: 20),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: value));
                      _toast('Copied');
                    })
                : null),
      ),
    );
  }

  Widget _qrCard(BuildContext context, bool running, bool paired, bool starting, String status) {
    final cs = Theme.of(context).colorScheme;
    final dotActive = running || paired;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        color: cs.surfaceContainerHigh.withValues(alpha: 0.6),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(children: [
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 500),
          switchInCurve: Curves.easeOutBack,
          transitionBuilder: (c, a) => ScaleTransition(scale: a, child: FadeTransition(opacity: a, child: c)),
          child: paired
              ? Hero(
                  key: const ValueKey('paired'),
                  tag: 'qr',
                  child: Container(
                    width: 220,
                    height: 220,
                    decoration: const BoxDecoration(color: Color(0xFF2ECC71), shape: BoxShape.circle),
                    child: const Icon(Icons.check_rounded, color: Colors.white, size: 120),
                  ))
              : running
                  ? Hero(
                      key: const ValueKey('qr'),
                      tag: 'qr',
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
                        child: QrImageView(
                          data: app.encodeInfo(),
                          size: 200,
                          backgroundColor: Colors.white,
                          errorCorrectionLevel: QrErrorCorrectLevel.M,
                          eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
                          dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Colors.black),
                        ),
                      ))
                  : Container(
                      key: const ValueKey('off'),
                      width: 228,
                      height: 228,
                      decoration: BoxDecoration(color: cs.onSurface.withValues(alpha: 0.06), borderRadius: BorderRadius.circular(20)),
                      child: Icon(Icons.qr_code_2_rounded, size: 110, color: cs.onSurface.withValues(alpha: 0.25)),
                    ),
        ),
        const SizedBox(height: 14),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          starting
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.5))
              : PulseDot(active: dotActive, color: app.serverState == ServerState.error ? cs.error : const Color(0xFF2ECC71)),
          const SizedBox(width: 6),
          Flexible(child: Text(status, textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600))),
        ]),
      ]),
    );
  }
}
