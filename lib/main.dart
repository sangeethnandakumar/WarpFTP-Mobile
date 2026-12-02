import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'app_state.dart';
import 'services/app_log.dart';
import 'services/platform_services.dart';
import 'ui/files_page.dart';
import 'ui/logs_page.dart';
import 'ui/onboarding.dart';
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
  late bool _onboarded = widget.app.settings.onboarded;

  ThemeData _build(ColorScheme cs) => ThemeData(
        useMaterial3: true,
        colorScheme: cs,
        scaffoldBackgroundColor: cs.brightness == Brightness.dark ? Color.alphaBlend(cs.primary.withValues(alpha: 0.03), const Color(0xFF0E1116)) : null,
        pageTransitionsTheme: const PageTransitionsTheme(builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
        }),
        navigationBarTheme: NavigationBarThemeData(
          height: 68,
          indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        ),
        snackBarTheme: SnackBarThemeData(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
      );

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF4F8CFF);
    final light = ColorScheme.fromSeed(seedColor: seed);
    final dark = ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.dark);
    return MaterialApp(
      title: 'WarpFTP',
      debugShowCheckedModeBanner: false,
      themeMode: switch (_theme) { 'light' => ThemeMode.light, 'dark' => ThemeMode.dark, _ => ThemeMode.system },
      theme: _build(light),
      darkTheme: _build(dark),
      home: _onboarded
          ? Shell(app: widget.app, onTheme: (t) => setState(() => _theme = t))
          : Onboarding(onDone: () {
              widget.app.settings.onboarded = true;
              setState(() => _onboarded = true);
            }),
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
  Timer? _autoSwitch;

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
    super.dispose();
  }

  void _onApp() {
    final paired = app.isPaired;
    if (paired && !_wasPaired) {
      _autoSwitch?.cancel();
      _autoSwitch = Timer(const Duration(milliseconds: 1300), () {
        if (mounted && app.isPaired && _index == 0) setState(() => _index = 1);
      });
    }
    if (!paired && _wasPaired) {
      setState(() => _index = 0);
    }
    _wasPaired = paired;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) app.onNetworkChanged();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final paired = app.isPaired;
        final active = app.hub.activeCount;
        final dests = <(String, IconData, IconData, Widget Function())>[
          ('Share', Icons.qr_code_2_outlined, Icons.qr_code_2_rounded, () => SharePage(app: app)),
          if (paired) ('Files', Icons.folder_outlined, Icons.folder_rounded, () => FilesPage(app: app)),
          if (paired) ('Transfers', Icons.swap_vert_outlined, Icons.swap_vert_rounded, () => TransfersPage(app: app)),
          ('Settings', Icons.settings_outlined, Icons.settings_rounded, () => SettingsPage(app: app, onTheme: widget.onTheme)),
          ('Logs', Icons.bug_report_outlined, Icons.bug_report_rounded, () => const LogsPage()),
        ];
        final idx = _index.clamp(0, dests.length - 1);
        return Scaffold(
          body: AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            switchInCurve: Curves.easeOutCubic,
            transitionBuilder: (c, a) => FadeTransition(opacity: a, child: SlideTransition(position: Tween(begin: const Offset(0.02, 0), end: Offset.zero).animate(a), child: c)),
            child: KeyedSubtree(key: ValueKey(dests[idx].$1), child: dests[idx].$4()),
          ),
          bottomNavigationBar: NavigationBar(
            selectedIndex: idx,
            onDestinationSelected: (i) => setState(() => _index = i),
            destinations: [
              for (final d in dests)
                NavigationDestination(
                  icon: d.$1 == 'Transfers' ? Badge(isLabelVisible: active > 0, label: Text('$active'), child: Icon(d.$2)) : Icon(d.$2),
                  selectedIcon: d.$1 == 'Transfers' ? Badge(isLabelVisible: active > 0, label: Text('$active'), child: Icon(d.$3)) : Icon(d.$3),
                  label: d.$1,
                ),
            ],
          ),
        );
      },
    );
  }
}
