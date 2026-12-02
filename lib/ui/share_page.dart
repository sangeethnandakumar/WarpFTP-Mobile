import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Colors, ScaffoldMessenger, SnackBar, SnackBarBehavior;
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../app_state.dart';
import '../protocol/connection_info.dart';
import '../services/app_log.dart';
import '../services/platform_services.dart';
import 'ios.dart';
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
  late final TextEditingController _name = TextEditingController(text: app.settings.deviceName);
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
      if (mounted) await iosAlert(context, 'Couldn\'t connect', e.toString());
    }
  }

  void _toast(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), behavior: SnackBarBehavior.floating));

  Future<void> _scan() async {
    final code = await Navigator.of(context).push<String>(CupertinoPageRoute(builder: (_) => const ScanPage(), fullscreenDialog: true));
    if (code != null) await _connect(code);
  }

  Future<void> _paste() async {
    final d = await Clipboard.getData(Clipboard.kTextPlain);
    final t = d?.text?.trim() ?? '';
    if (ConnectionInfo.tryDecode(t) == null) {
      if (mounted) await iosAlert(context, 'Nothing to paste', 'The clipboard doesn\'t hold a WarpFTP code.');
      return;
    }
    await _connect(t);
  }

  Future<void> _changeFolder() async {
    try {
      final path = await FilePicker.getDirectoryPath();
      if (path != null) await app.changeSharedFolder(path);
    } catch (e, st) {
      appLog.error('share', e, st, 'Changing shared folder failed');
      if (mounted) await iosAlert(context, 'Couldn\'t change the folder', e is String ? e : '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final running = app.serverRunning;
        final paired = app.isPaired;
        final starting = app.serverState == ServerState.starting || app.pairing;
        final statusText = app.pairing ? app.pairingStatus : (paired ? 'Paired with ${app.peerName}' : app.serverMessage);
        return IosPage(
          title: 'WarpFTP',
          children: [
            if (_clipCode != null && !paired)
              IosSection(children: [
                IosRow(
                  leading: IosIconBadge(CupertinoIcons.doc_on_clipboard, ios.blue),
                  title: 'Code on your clipboard',
                  subtitle: 'Tap to connect now',
                  onTap: () => _connect(_clipCode!),
                  trailing: CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size(32, 32),
                    onPressed: () => setState(() {
                      _clipDismissed = _clipCode!;
                      _clipCode = null;
                    }),
                    child: Icon(CupertinoIcons.xmark_circle_fill, color: ios.tertiary),
                  ),
                ),
              ]),
            if (app.lastEnd.isNotEmpty && !paired)
              IosSection(children: [
                IosRow(leading: IosIconBadge(CupertinoIcons.link, ios.orange), title: 'Disconnected', subtitle: app.lastEnd),
              ]),
            _qrCard(context, ios, running, paired, starting, statusText),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
              child: paired
                  ? IosButton(label: 'Unpair', icon: CupertinoIcons.link, tinted: true, destructive: true, onPressed: app.disconnect)
                  : Column(children: [
                      IosButton(label: 'Scan QR Code', icon: CupertinoIcons.qrcode_viewfinder, onPressed: starting ? null : _scan),
                      const SizedBox(height: 8),
                      IosButton(label: 'Paste & Connect', icon: CupertinoIcons.doc_on_clipboard, tinted: true, onPressed: starting ? null : _paste),
                    ]),
            ),
            IosSection(header: 'Server', children: [
              if (running)
                IosRow(
                  leading: IosIconBadge(CupertinoIcons.stop_fill, ios.red),
                  title: 'Stop Server',
                  onTap: app.stopServer,
                )
              else
                IosRow(
                  leading: IosIconBadge(CupertinoIcons.play_fill, ios.green),
                  title: starting ? 'Starting…' : 'Start Server',
                  onTap: starting ? null : app.startServer,
                ),
              if (running)
                IosRow(
                  leading: IosIconBadge(CupertinoIcons.doc_on_doc, ios.blue),
                  title: 'Copy Connection Code',
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: app.encodeInfo()));
                    _toast('Connection code copied');
                  },
                ),
              if (running)
                IosRow(
                  leading: IosIconBadge(CupertinoIcons.wifi, ios.purple),
                  title: 'Address',
                  subtitle: app.ftpUrl,
                  onTap: () {
                    Clipboard.setData(ClipboardData(text: app.ftpUrl));
                    _toast('Address copied');
                  },
                ),
            ]),
            IosSection(
              header: 'This device',
              footer: Platform.isIOS ? 'Files shared from this iPhone live in the Files app under WarpFTP.' : null,
              children: [
                IosRow(
                  leading: IosIconBadge(CupertinoIcons.folder_fill, ios.orange),
                  title: 'Shared Folder',
                  subtitle: app.sharedFolder,
                  chevron: !Platform.isIOS,
                  onTap: Platform.isIOS ? null : _changeFolder,
                ),
                IosRow(
                  title: 'Name',
                  trailing: SizedBox(
                    width: 190,
                    child: CupertinoTextField(
                      controller: _name,
                      focusNode: _nameFocus,
                      maxLength: 32,
                      textAlign: TextAlign.end,
                      placeholder: app.defaultDeviceName,
                      decoration: null,
                      style: TextStyle(color: ios.secondary, fontSize: 17),
                      onSubmitted: (_) => _saveName(),
                      suffix: AnimatedOpacity(
                        opacity: _saved ? 1 : 0,
                        duration: const Duration(milliseconds: 250),
                        child: Padding(padding: const EdgeInsets.only(left: 6), child: Icon(CupertinoIcons.checkmark_circle_fill, size: 18, color: ios.green)),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _qrCard(BuildContext context, Ios ios, bool running, bool paired, bool starting, String status) {
    final dotActive = running || paired;
    return IosSection(
      children: [
        Padding(
          padding: const EdgeInsets.all(20),
          child: Column(children: [
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 500),
              switchInCurve: Curves.easeOutBack,
              transitionBuilder: (c, a) => ScaleTransition(scale: a, child: FadeTransition(opacity: a, child: c)),
              child: paired
                  ? Container(
                      key: const ValueKey('paired'),
                      width: 200,
                      height: 200,
                      decoration: BoxDecoration(color: ios.green, shape: BoxShape.circle),
                      child: const Icon(CupertinoIcons.checkmark_alt, color: Colors.white, size: 110),
                    )
                  : running
                      ? Container(
                          key: const ValueKey('qr'),
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(18), border: Border.all(color: ios.separator, width: Ios.hairline)),
                          child: QrImageView(
                            data: app.encodeInfo(),
                            size: 200,
                            backgroundColor: Colors.white,
                            errorCorrectionLevel: QrErrorCorrectLevel.M,
                            eyeStyle: const QrEyeStyle(eyeShape: QrEyeShape.square, color: Colors.black),
                            dataModuleStyle: const QrDataModuleStyle(dataModuleShape: QrDataModuleShape.square, color: Colors.black),
                          ),
                        )
                      : Container(
                          key: const ValueKey('off'),
                          width: 228,
                          height: 228,
                          decoration: BoxDecoration(color: ios.card2, borderRadius: BorderRadius.circular(18)),
                          child: Icon(CupertinoIcons.qrcode, size: 100, color: ios.tertiary),
                        ),
            ),
            const SizedBox(height: 14),
            Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              starting
                  ? const CupertinoActivityIndicator()
                  : PulseDot(active: dotActive, color: app.serverState == ServerState.error ? ios.red : ios.green),
              const SizedBox(width: 6),
              Flexible(child: Text(status, textAlign: TextAlign.center, style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: ios.label))),
            ]),
          ]),
        ),
      ],
    );
  }
}
