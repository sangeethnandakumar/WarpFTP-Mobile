import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

/// App settings persisted in shared_preferences. Load once with [load], then read/write synchronously.
class Settings {
  final SharedPreferences _p;
  Settings._(this._p);

  static Future<Settings> load() async => Settings._(await SharedPreferences.getInstance());

  String get sharedFolder => _p.getString('sharedFolder') ?? '';
  set sharedFolder(String v) => _p.setString('sharedFolder', v);

  /// Stable random id of this install: the `from` / `to` of WebSocket commands.
  String get deviceId {
    var id = _p.getString('deviceId') ?? '';
    if (id.isEmpty) {
      final r = Random.secure();
      id = List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
      _p.setString('deviceId', id);
    }
    return id;
  }

  String get deviceName => _p.getString('deviceName') ?? '';
  set deviceName(String v) => _p.setString('deviceName', v.length > 32 ? v.substring(0, 32) : v);

  bool get noSpeedLimit => _p.getBool('noSpeedLimit') ?? false;
  set noSpeedLimit(bool v) => _p.setBool('noSpeedLimit', v);

  double get speedLimitMbps => _p.getDouble('speedLimitMbps') ?? 5.0;
  set speedLimitMbps(double v) => _p.setDouble('speedLimitMbps', v.clamp(0.1, 10000));

  int get port => _p.getInt('port') ?? 2121;
  set port(int v) => _p.setInt('port', v.clamp(1024, 65535));

  bool get keepAwake => _p.getBool('keepAwake') ?? true;
  set keepAwake(bool v) => _p.setBool('keepAwake', v);

  bool get autoStart => _p.getBool('autoStart') ?? true;
  set autoStart(bool v) => _p.setBool('autoStart', v);

  /// 'system' | 'light' | 'dark'
  String get theme => _p.getString('theme') ?? 'system';
  set theme(String v) => _p.setString('theme', v);

  bool get onboarded => _p.getBool('onboarded') ?? false;
  set onboarded(bool v) => _p.setBool('onboarded', v);

  String get lastLocalDir => _p.getString('lastLocalDir') ?? '';
  set lastLocalDir(String v) => _p.setString('lastLocalDir', v);

  String get lastRemoteDir => _p.getString('lastRemoteDir') ?? '/';
  set lastRemoteDir(String v) => _p.setString('lastRemoteDir', v);

  List<String> get pinned => _p.getStringList('pinned') ?? [];
  set pinned(List<String> v) => _p.setStringList('pinned', v);

  /// sort per side: {"field":"name|size|modified|created","asc":true}
  ({String field, bool asc}) sortFor(String side) {
    final s = _p.getString('sort.$side');
    if (s == null) return (field: 'name', asc: true);
    try {
      final j = jsonDecode(s) as Map;
      return (field: j['field'] as String, asc: j['asc'] as bool);
    } catch (_) {
      return (field: 'name', asc: true);
    }
  }

  void setSort(String side, String field, bool asc) =>
      _p.setString('sort.$side', jsonEncode({'field': field, 'asc': asc}));

  /// KB/s limit for logging / display; the worker takes bytes/s.
  int get limitBytesPerSec => noSpeedLimit ? 0 : (speedLimitMbps * 1000 / 8 * 1000).round();
}
