import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'app_state.dart';
import 'services/app_log.dart';
import 'services/platform_services.dart';
import 'transfers/models.dart';
import 'ui/files_page.dart';
import 'ui/ios.dart';
import 'ui/logs_page.dart';
import 'ui/settings_page.dart';
import 'ui/share_page.dart';
import 'ui/transfers_page.dart';

Future<void> main() async {
  runZonedGuarded(() async {
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (d) {
      appLog.error('flutter', d.exception, d.stack, d.context?.toDescription() ?? 'Framework error');
      FlutterError.presentError(d);
    };
    PlatformDispatcher.instance.onError = (e, st) {
      appLog.error('unhandled', e, st);
      return true;
    };
    FlutterForegroundTask.initCommunicationPort();
    final app = AppState();
    await PlatformServices.instance.init();
    await app.init();
    appLog.info('app', 'WarpFTP started on ${Platform.operatingSystem}');
    runApp(WarpApp(app: app));
  }, (e, st) => appLog.error('unhandled', e, st));
}

class WarpApp extends StatefulWidget {
  final AppState app;
  const WarpApp({super.key, required this.app});
  @override
  State<WarpApp> createState() => _WarpAppState();
}

class _WarpAppState extends State<WarpApp> {
  late String _theme = widget.app.settings.theme;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WarpFTP',
      debugShowCheckedModeBanner: false,
      themeMode: switch (_theme) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system },
      theme: Ios.theme(Brightness.light),
      darkTheme: Ios.theme(Brightness.dark),
      home: Shell(app: widget.app, onTheme: (t) => setState(() => _theme = t)),
    );
  }
}

class Shell extends StatefulWidget {
  final AppState app;
  final ValueChanged<String> onTheme;
  const Shell({super.key, required this.app, required this.onTheme});
  @override
  State<Shell> createState() => _ShellState();
}

class _ShellState extends State<Shell> with WidgetsBindingObserver {
  AppState get app => widget.app;
  int _index = 0; // index into the *visible* destination list
  bool _wasPaired = false;
  StreamSubscription? _net;
  Timer? _autoSwitch, _backToFiles;
  // Tab positions while paired: Share 0, Files 1, Transfers 2, Settings 3, Logs 4.
  static const _filesTab = 1, _transfersTab = 2;
  bool _xfersBusy = false; // a transfer is currently moving
  bool _autoOnTransfers = false; // we moved the user to Transfers by ourselves
  DateTime _busySince = DateTime.now();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    app.addListener(_onApp);
    try {
      _net = Connectivity().onConnectivityChanged.listen((_) => app.onNetworkChanged());
    } catch (_) {}
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    app.removeListener(_onApp);
    _net?.cancel();
    _autoSwitch?.cancel();
    _backToFiles?.cancel();
    super.dispose();
  }

  void _onApp() {
    final paired = app.isPaired;
    if (paired && !_wasPaired) {
      app.filesTab = 1; // land on the other device's folders, not our own
      _autoSwitch?.cancel();
      _autoSwitch = Timer(const Duration(milliseconds: 700), () {
        if (mounted && app.isPaired && _index == 0) setState(() => _index = 1);
      });
    }
    if (!paired && _wasPaired) {
      setState(() => _index = 0);
    }
    _wasPaired = paired;
    if (paired) _followTransfers();
  }

  /// Quick help: when a transfer starts while the user is browsing files, show it; when it finishes
  /// (without errors) go back to Files. Any manual tab change takes over from this.
  void _followTransfers() {
    final busy = app.hub.items.any((i) => i.state == TState.queued || i.state == TState.connecting || i.state == TState.running);
    if (busy == _xfersBusy) return;
    _xfersBusy = busy;
    if (busy) {
      _backToFiles?.cancel();
      _busySince = DateTime.now();
      if (_index == _filesTab) {
        setState(() => _index = _transfersTab);
        _autoOnTransfers = true;
      }
    } else if (_autoOnTransfers) {
      // short delay so a queue moving on to its next item does not flicker between tabs
      _backToFiles?.cancel();
      _backToFiles = Timer(const Duration(milliseconds: 900), () {
        if (!mounted || _xfersBusy || !_autoOnTransfers) return;
        _autoOnTransfers = false;
        final failed = app.hub.items.any((i) => i.state == TState.failed && i.started.isAfter(_busySince));
        if (!failed && _index == _transfersTab) setState(() => _index = _filesTab); // stay put to show errors
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) app.onNetworkChanged();
  }

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    SystemChrome.setSystemUIOverlayStyle(ios.dark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark);
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final paired = app.isPaired;
        final active = app.hub.activeCount;
        final dests = <({String label, IconData icon, IconData activeIcon, int badge, Widget Function() page})>[
          (label: 'Share', icon: CupertinoIcons.qrcode, activeIcon: CupertinoIcons.qrcode, badge: 0, page: () => SharePage(app: app)),
          if (paired) (label: 'Files', icon: CupertinoIcons.folder, activeIcon: CupertinoIcons.folder_fill, badge: 0, page: () => FilesPage(app: app)),
          if (paired) (label: 'Transfers', icon: CupertinoIcons.arrow_up_arrow_down_circle, activeIcon: CupertinoIcons.arrow_up_arrow_down_circle_fill, badge: active, page: () => TransfersPage(app: app)),
          (label: 'Settings', icon: CupertinoIcons.gear, activeIcon: CupertinoIcons.gear_solid, badge: 0, page: () => SettingsPage(app: app, onTheme: widget.onTheme)),
          (label: 'Logs', icon: CupertinoIcons.ant, activeIcon: CupertinoIcons.ant_fill, badge: 0, page: () => const LogsPage()),
        ];
        final idx = _index.clamp(0, dests.length - 1);
        return Scaffold(
          backgroundColor: ios.bg,
          body: Column(children: [
            if (app.streaming)
              Container(
                width: double.infinity,
                color: ios.blue,
                padding: EdgeInsets.fromLTRB(16, MediaQuery.of(context).padding.top + 6, 16, 6),
                child: Text('Streaming a video to ${app.peerName.isEmpty ? 'the other device' : app.peerName} - keep this screen on',
                    textAlign: TextAlign.center, style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
              ),
            Expanded(
              child: MediaQuery.removePadding(
                context: context,
                removeTop: app.streaming,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  transitionBuilder: (c, a) => FadeTransition(opacity: a, child: c),
                  child: KeyedSubtree(key: ValueKey(dests[idx].label), child: dests[idx].page()),
                ),
              ),
            ),
          ]),
          bottomNavigationBar: IosTabBar(
            index: idx,
            onTap: (i) {
              PlatformServices.instance.hapticLight();
              _autoOnTransfers = false; // the user is driving now
              setState(() => _index = i);
            },
            items: [for (final d in dests) (label: d.label, icon: d.icon, activeIcon: d.activeIcon, badge: d.badge)],
          ),
        );
      },
    );
  }
}
