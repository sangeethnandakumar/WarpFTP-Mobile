import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../app_state.dart';
import '../core/format.dart';
import '../transfers/models.dart';

/// Android foreground service + notifications, haptics. All calls are no-ops on unsupported platforms.
class PlatformServices {
  PlatformServices._();
  static final instance = PlatformServices._();

  final _notif = FlutterLocalNotificationsPlugin();
  bool _notifReady = false;
  bool _fgReady = false;
  AppState? _app;

  bool get _mobile => Platform.isAndroid || Platform.isIOS;

  Future<void> init() async {
    if (!_mobile) return;
    try {
      await _notif.initialize(settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        iOS: DarwinInitializationSettings(requestAlertPermission: true, requestBadgePermission: false, requestSoundPermission: false),
      ));
      _notifReady = true;
    } catch (_) {}
    if (Platform.isAndroid) {
      try {
        FlutterForegroundTask.init(
          androidNotificationOptions: AndroidNotificationOptions(
            channelId: 'warpftp_server',
            channelName: 'WarpFTP server',
            channelDescription: 'Keeps the file server alive while transferring',
            channelImportance: NotificationChannelImportance.LOW,
            priority: NotificationPriority.LOW,
          ),
          iosNotificationOptions: const IOSNotificationOptions(),
          foregroundTaskOptions: ForegroundTaskOptions(
            eventAction: ForegroundTaskEventAction.nothing(),
            allowWakeLock: true,
            allowWifiLock: true,
          ),
        );
        _fgReady = true;
      } catch (_) {}
    }
  }

  Future<void> onServerStarted(AppState app) async {
    _app = app;
    if (!_mobile) return;
    if (Platform.isAndroid && _fgReady) {
      try {
        if (!await FlutterForegroundTask.isRunningService) {
          await FlutterForegroundTask.startService(
            serviceId: 4242,
            notificationTitle: 'WarpFTP is ready',
            notificationText: 'Sharing ${app.sharedFolder}',
            notificationButtons: const [NotificationButton(id: 'stop', text: 'Stop')],
          );
        }
        app.hub.addListener(_updateOngoing);
      } catch (_) {}
    }
  }

  Future<void> onServerStopped() async {
    _app?.hub.removeListener(_updateOngoing);
    if (Platform.isAndroid && _fgReady) {
      try {
        await FlutterForegroundTask.stopService();
      } catch (_) {}
    }
  }

  int _lastUpdate = 0;
  void _updateOngoing() {
    final app = _app;
    if (app == null) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastUpdate < 1000) return;
    _lastUpdate = now;
    final active = app.hub.items.where((i) => i.active && i.state == TState.running).toList();
    String text;
    if (active.isEmpty) {
      text = app.isPaired ? 'Paired with ${app.peerName}' : 'Ready to pair';
    } else {
      final speed = active.fold<double>(0, (a, b) => a + b.speed);
      final pct = active.fold<double>(0, (a, b) => a + b.percent) / active.length;
      text = '${active.length} transfer${active.length == 1 ? '' : 's'} · ${pct.round()}% · ${formatSpeed(speed)}';
    }
    try {
      FlutterForegroundTask.updateService(notificationTitle: 'WarpFTP', notificationText: text);
    } catch (_) {}
  }

  Future<void> notifyTransferDone(TransferItem t, bool ok) async {
    if (!_notifReady) return;
    try {
      await _notif.show(
        id: t.id.hashCode & 0x7fffffff,
        title: ok ? 'Transfer complete' : 'Transfer failed',
        body: t.name,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails('warpftp_done', 'Transfers', importance: Importance.defaultImportance),
          iOS: DarwinNotificationDetails(),
        ),
      );
    } catch (_) {}
    hapticSuccess();
  }

  void hapticSuccess() {
    if (!_mobile) return;
    HapticFeedback.mediumImpact();
  }

  void hapticLight() {
    if (!_mobile) return;
    HapticFeedback.selectionClick();
  }

  void hapticError() {
    if (!_mobile) return;
    HapticFeedback.heavyImpact();
  }
}
