import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'ftp/entry.dart';
import 'ftp/ftp_client.dart';
import 'ftp/ftp_server.dart';
import 'ftp/ftp_server_host.dart';
import 'protocol/connection_info.dart';
import 'protocol/control_server.dart';
import 'protocol/pair_session.dart';
import 'services/app_log.dart';
import 'services/net_utils.dart';
import 'services/platform_services.dart';
import 'services/settings.dart';
import 'transfers/hub.dart';
import 'transfers/models.dart';
import 'transfers/runner.dart';
import 'transfers/worker.dart';

enum ServerState { stopped, starting, running, error }

/// Central controller: servers, pairing session, transfers. UI listens to this.
class AppState extends ChangeNotifier implements PairHost, RunnerHost {
  late final Settings settings;
  @override
  final TransferHub hub = TransferHub();
  late final TransferRunner runner = TransferRunner(this);
  final FtpServerHost _ftpHost = FtpServerHost();
  final ControlServer _control = ControlServer();

  ServerState serverState = ServerState.stopped;
  String serverMessage = 'Server stopped';
  String? lastError; // transient banner text for UI
  String _host = '';
  int _ftpPortActual = 0, _wsPort = 0;
  String _password = '';
  PairSession? _session;
  bool pairing = false;
  String pairingStatus = '';
  String lastEnd = '';
  String _tempDir = '';
  String _logDir = '';
  String defaultDeviceName = 'This device';
  bool ready = false;
  /// Installed version as major.minor.patch (CI sets the patch to the build run number).
  String appVersion = '';
  /// Which page of the (narrow) Files tab is showing: 0 = this device, 1 = the paired device.
  int filesTab = 0;
  String _lastPeerName = '';
  StreamSubscription? _evSub, _finSub;

  final _folderChanged = StreamController<({bool remote, String path})>.broadcast();
  Stream<({bool remote, String path})> get folderChanged => _folderChanged.stream;

  // ---- init -------------------------------------------------------------------------------

  /// Phones have no Start/Stop controls: the server runs whenever there is a network.
  static bool get isMobile => Platform.isIOS || Platform.isAndroid;

  /// Test hook: pretend this is the LAN address (e.g. 127.0.0.1) and use [baseDir] instead of plugin dirs.
  String? lanOverride;

  Future<void> init({String? baseDir}) async {
    settings = await Settings.load();
    try {
      appVersion = (await PackageInfo.fromPlatform()).version;
    } catch (_) {}
    try {
      final di = DeviceInfoPlugin();
      if (Platform.isAndroid) {
        final a = await di.androidInfo;
        defaultDeviceName = a.model;
      } else if (Platform.isIOS) {
        final i = await di.iosInfo;
        defaultDeviceName = i.name.isNotEmpty ? i.name : i.model;
      } else if (Platform.isWindows) {
        defaultDeviceName = Platform.localHostname;
      } else {
        defaultDeviceName = Platform.localHostname;
      }
    } catch (_) {}
    if (baseDir != null) {
      _tempDir = p.join(baseDir, 'tmp');
      _logDir = baseDir;
    } else {
      final tmp = await getTemporaryDirectory();
      _tempDir = p.join(tmp.path, 'warpftp');
      _logDir = (await getApplicationSupportDirectory()).path;
    }
    await Directory(_tempDir).create(recursive: true);
    final fallback = baseDir != null ? p.join(baseDir, 'share') : await _defaultShared();
    var shared = settings.sharedFolder;
    // iOS: only the app's own Documents folder gives full create/read/update/delete. A folder picked in the
    // Files app lives in a File Provider container the app is not allowed to list ("Operation not permitted").
    if (Platform.isIOS && baseDir == null) shared = fallback;
    if (shared.isEmpty || !await isWritableFolder(shared)) {
      if (shared.isNotEmpty && shared != fallback) {
        appLog.warn('storage', 'Shared folder "$shared" is not readable/writable; using "$fallback" instead.');
      }
      shared = fallback;
    }
    settings.sharedFolder = shared;
    await Directory(settings.sharedFolder).create(recursive: true);
    hub.root = settings.sharedFolder;
    _finSub = hub.finished.listen(_onTransferFinished);
    hub.addListener(notifyListeners);
    ready = true;
    if (!hasDeviceName) serverMessage = nameRequiredMessage;
    notifyListeners();
    if ((settings.autoStart || isMobile) && baseDir == null) {
      unawaited(startServer());
    }
  }

  Future<String> _defaultShared() async {
    try {
      if (Platform.isAndroid) {
        final d = await getExternalStorageDirectory();
        if (d != null) return p.join(d.path, 'WarpFTP');
      }
      if (Platform.isIOS) {
        return (await getApplicationDocumentsDirectory()).path;
      }
      final d = await getDownloadsDirectory();
      if (d != null) return p.join(d.path, 'WarpFTP');
    } catch (_) {}
    return p.join((await getApplicationDocumentsDirectory()).path, 'WarpFTP');
  }

  @override
  String get deviceId => settings.deviceId;

  @override
  String get deviceName => settings.deviceName.trim().isEmpty ? defaultDeviceName : settings.deviceName.trim();

  /// A server can only run, and a connection only be made, once the user has named this device.
  bool get hasDeviceName => settings.deviceName.trim().isNotEmpty;
  static const nameRequiredMessage = 'Name this device to get started';

  /// Saves the device name. Naming the device brings the server up (where it starts by itself);
  /// clearing the name shuts it down again.
  Future<void> setDeviceName(String name) async {
    settings.deviceName = name.trim();
    if (!hasDeviceName) {
      if (serverState != ServerState.stopped) await stopServer();
      serverMessage = nameRequiredMessage;
      notifyListeners();
    } else if (serverState != ServerState.running && serverState != ServerState.starting && (isMobile || settings.autoStart)) {
      await startServer();
    } else {
      notifyListeners();
    }
  }

  // ---- server -----------------------------------------------------------------------------

  ConnectionInfo? get connection => serverState == ServerState.running ? ConnectionInfo(_host, _ftpPortActual, 'warp', _password, _wsPort) : null;
  bool get serverRunning => serverState == ServerState.running;
  String get sharedFolder => settings.sharedFolder;
  bool get isPaired => _session?.isPaired ?? false;
  String get peerName => _session?.peerName ?? '';
  String? get peerHost => _session?.peerHost;
  String get ftpUrl => 'ftp://warp:$_password@$_host:$_ftpPortActual/';

  Future<void> startServer() async {
    if (serverState == ServerState.starting || serverState == ServerState.running) return;
    if (!hasDeviceName) {
      serverState = ServerState.stopped;
      serverMessage = nameRequiredMessage;
      notifyListeners();
      return;
    }
    serverState = ServerState.starting;
    serverMessage = 'Starting server…';
    notifyListeners();
    try {
      final ip = lanOverride ?? await findLanAddress();
      if (ip == null) throw const SocketException('No network connection found. Connect to Wi-Fi and try again.');
      _password = _newPassword();
      final root = settings.sharedFolder;
      await Directory(root).create(recursive: true);
      hub.root = root;
      final ftpPort = await findFreePort(settings.port);
      _ftpPortActual = await _ftpHost.start(root: root, user: 'warp', password: _password, lanIp: ip, port: ftpPort);
      _evSub?.cancel();
      _evSub = _ftpHost.events.listen(_onFtpEvent);
      final wsPort = await findFreePort(_ftpPortActual + 1);
      _control
        ..onLog = appLog.add
        ..shareRoot = (() => settings.sharedFolder)
        ..onStream = _onStreamActivity
        ..hasSession = (() => _session != null)
        ..onPeer = _onIncomingPeer;
      _wsPort = await _control.start(wsPort, _password);
      _host = ip;
      appLog.info('server', 'Server running on $ip: FTP $_ftpPortActual, WS $_wsPort, sharing ${settings.sharedFolder}');
      serverState = ServerState.running;
      serverMessage = 'Ready - scan with another WarpFTP';
      if (settings.keepAwake) {
        try {
          await WakelockPlus.enable();
        } catch (_) {}
      }
      await PlatformServices.instance.onServerStarted(this);
    } catch (e, st) {
      appLog.error('server', e, st, 'Server start failed');
      serverState = ServerState.error;
      serverMessage = e is SocketException ? e.message : 'Couldn\'t start the server: $e';
      await _ftpHost.stop();
      await _control.stop();
    }
    notifyListeners();
  }

  Future<void> stopServer() async {
    await disconnect();
    await _ftpHost.stop();
    await _control.stop();
    _evSub?.cancel();
    serverState = ServerState.stopped;
    serverMessage = 'Server stopped';
    try {
      await WakelockPlus.disable();
    } catch (_) {}
    await PlatformServices.instance.onServerStopped();
    notifyListeners();
  }

  /// Called when Wi-Fi changes: if the address we advertised is gone, stop the server.
  Future<void> onNetworkChanged() async {
    if (serverState == ServerState.starting) return;
    final ip = await findLanAddress();
    if (serverState != ServerState.running) {
      // phones: come back up on their own as soon as a network appears
      if (isMobile && ip != null) await startServer();
      return;
    }
    if (ip != _host) {
      await stopServer();
      if (isMobile && ip != null) {
        await startServer();
        return;
      }
      serverState = ServerState.error;
      serverMessage = ip == null ? 'Wi-Fi connection lost. Reconnect and start the server again.' : 'Network changed. Restart the server for a new code.';
      notifyListeners();
    }
  }

  static String _newPassword() {
    final r = Random.secure();
    return List.generate(4, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// True when [dir] exists (or can be created) and we can list, create and delete inside it.
  static Future<bool> isWritableFolder(String dir) async {
    try {
      final d = Directory(dir);
      await d.create(recursive: true);
      await d.list().take(1).toList();
      final probe = File(p.join(dir, '.warpftp-write-test'));
      await probe.writeAsString('ok');
      await probe.delete();
      return true;
    } catch (e, st) {
      appLog.error('storage', e, st, 'Folder "$dir" failed the read/write check');
      return false;
    }
  }

  /// Switches the shared folder. Throws a readable message if the app cannot fully use it.
  Future<void> changeSharedFolder(String path) async {
    if (isMobile) {
      throw 'On phones WarpFTP always shares its own folder. Other folders are not accessible to apps.';
    }
    if (!await isWritableFolder(path)) {
      throw 'WarpFTP can\'t read and write in that folder. Pick a different one.';
    }
    settings.sharedFolder = path;
    hub.root = path;
    if (serverRunning) {
      final wasPaired = isPaired;
      await stopServer();
      await startServer();
      if (wasPaired) lastEnd = 'Shared folder changed - pair again.';
    }
    notifyListeners();
  }

  // ---- third-party ftp clients ------------------------------------------------------------

  void _onFtpEvent(FtpServerEvent e) {
    if (e.remoteIp == peerHost) return; // the paired WarpFTP reports its own transfers
    if (e.kind == 'begin') {
      hub.beginExternal(e.id, e.cmd == 'RETR', e.path);
    } else {
      hub.endExternal(e.id, e.ok);
      if (e.cmd != 'RETR') {
        _folderChanged.add((remote: false, path: p.posix.dirname(e.path)));
        _session?.notify({'type': 'refresh', 'owner': 'me', 'path': p.posix.dirname(e.path)}); // a third-party client changed our share
      }
    }
  }

  void _onTransferFinished(TransferItem t) {
    if (t.isMirror) {
      // the peer finished sending into our share: refresh the folder it landed in
      if (!t.outgoing && t.destDir.isNotEmpty) _folderChanged.add((remote: false, path: t.destDir));
      return;
    }
    if (t.outgoing) {
      _folderChanged.add((remote: true, path: t.destDir));
      announceDirChanged(remote: true, path: t.destDir);
    } else {
      _folderChanged.add((remote: false, path: t.destDir));
      announceDirChanged(remote: false, path: t.destDir);
    }
    PlatformServices.instance.notifyTransferDone(t, true);
  }

  // ---- pairing ----------------------------------------------------------------------------

  void _onIncomingPeer(WebSocket ws, String ip) {
    if (_session != null) {
      ws.close();
      return;
    }
    lastEnd = '';
    final s = PairSession(ws, ip, true, this);
    _session = s;
    s.start();
    pairingStatus = 'Pairing…';
    notifyListeners();
  }

  /// Initiator side: connect to the device described by [info]. Throws a friendly message on failure.
  Future<void> connect(ConnectionInfo info) async {
    if (!hasDeviceName) throw 'Give this device a name first.';
    if (_session != null) throw 'Already paired. Unpair first.';
    pairing = true;
    pairingStatus = 'Starting this device…';
    notifyListeners();
    try {
      if (!serverRunning) {
        await startServer();
        if (!serverRunning) throw serverMessage;
      }
      pairingStatus = 'Connecting…';
      notifyListeners();
      WebSocket ws;
      try {
        ws = await WebSocket.connect('ws://${info.host}:${info.wsPort}/warp?key=${Uri.encodeQueryComponent(info.pass)}')
            .timeout(const Duration(seconds: 8));
        ws.pingInterval = null;
      } catch (e, st) {
        appLog.error('pairing', e, st, 'WebSocket connect to ${info.host}:${info.wsPort} failed');
        final m = e.toString();
        throw m.contains('409')
            ? 'That device is already paired with another device.'
            : m.contains('401')
                ? 'The connection string was rejected (wrong or out of date).'
                : 'Couldn\'t reach that device: ${e is TimeoutException ? 'timed out' : m.replaceFirst('WebSocketException: ', '')}';
      }
      if (_session != null) {
        ws.close();
        throw 'Already paired.';
      }
      lastEnd = '';
      final s = PairSession(ws, info.host, false, this);
      _session = s;
      pairingStatus = 'Exchanging keys…';
      notifyListeners();
      s.start();
      if (!await s.pairedFuture) throw s.endReason.isEmpty ? 'Pairing failed.' : s.endReason;
    } finally {
      pairing = false;
      pairingStatus = '';
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    final s = _session;
    if (s != null) await s.close('Unpaired');
  }

  // ---- PairHost ---------------------------------------------------------------------------

  @override
  int get wsPort => _wsPort;
  @override
  int get ftpPort => _ftpPortActual;
  @override
  String get ftpUser => 'warp';
  @override
  String get ftpPass => _password;
  @override
  PairSession? get session => _session;

  @override
  void onSessionChanged() {
    serverMessage = isPaired ? 'Paired with $peerName' : serverMessage;
    PlatformServices.instance.hapticSuccess();
    if (isPaired) {
      if (_lastPeerName == peerName) runner.resumeAllPaused(); // same device came back: auto-resume
      _lastPeerName = peerName;
    }
    notifyListeners();
  }

  @override
  void onSessionEnded(PairSession s) {
    if (_session == s) _session = null;
    lastEnd = s.endReason;
    appLog.warn('pairing', 'Session ended: ${s.endReason}');
    runner.pauseAll(s.endReason);
    if (serverRunning) serverMessage = 'Ready - scan with another WarpFTP';
    notifyListeners();
  }

  @override
  void onXfer(Map<String, dynamic> m) => hub.applyRemote(m);

  // ---- video streaming (HTTP GET /stream on the control server) ----------------------------

  int _streams = 0;
  Timer? _streamIdle;
  /// True while the peer is streaming one of our videos: keep the screen on and say so in the UI.
  bool streaming = false;

  void _onStreamActivity(bool active) {
    _streams += active ? 1 : -1;
    if (active) {
      _streamIdle?.cancel();
      if (!streaming) {
        streaming = true;
        _wake(true);
        notifyListeners();
      }
    } else if (_streams <= 0) {
      _streams = 0;
      _streamIdle?.cancel();
      // a player issues many short range requests: only call it finished after a quiet moment
      _streamIdle = Timer(const Duration(seconds: 5), () {
        streaming = false;
        if (!settings.keepAwake || !serverRunning) _wake(false);
        notifyListeners();
      });
    }
  }

  /// Screen wake lock; failures (no platform support, tests) are not worth reporting.
  void _wake(bool on) => Future<void>.sync(() => on ? WakelockPlus.enable() : WakelockPlus.disable()).catchError((Object _) {});

  /// Can the paired device's videos be played straight from it (it sent its `ws` port and password)?
  bool get canStreamFromPeer => _session?.canStream ?? false;

  /// `http://<peer>:<ws>/stream?key=<pass>&path=<ftp path>` for a file in the peer's share.
  Uri? streamUri(String ftpPath) {
    final s = _session;
    if (s == null || !s.canStream) return null;
    return Uri(scheme: 'http', host: s.peerHost, port: s.peerWsPort, path: '/stream', queryParameters: {'key': s.peerFtpPass, 'path': ftpPath});
  }

  // ---- directory sync over the WebSocket ---------------------------------------------------

  /// `{"type":"refresh","owner":"me"|"you","path":"/x/y"}` - a directory changed; re-list it if it is on screen.
  /// `owner` is relative to the sender: "me" = a folder in the sender's share (so the receiver refreshes its
  /// pane for the other device), "you" = a folder in the receiver's share (the receiver's own files pane).
  /// `path` is FTP-style inside that share; "" or "/" is the shared folder itself.
  @override
  void onRefresh(Map<String, dynamic> m) {
    final owner = m['owner'], raw = m['path'];
    if (raw is! String || (owner != 'me' && owner != 'you')) return;
    final path = _ftpNorm(raw);
    try {
      _folderChanged.add(owner == 'you' ? (remote: false, path: _jail(path)) : (remote: true, path: path));
    } catch (e, st) {
      appLog.error('refresh', e, st, 'Ignoring refresh for "$raw"');
    }
  }

  static String _ftpNorm(String s) => '/${s.replaceAll('\\', '/').split('/').where((e) => e.isNotEmpty && e != '.').join('/')}';

  /// Tells the paired device that a directory changed, so it can refresh it on screen.
  /// [remote] false: [path] is a local folder of this device; true: an FTP path in the peer's share.
  void announceDirChanged({required bool remote, required String path}) {
    final s = _session;
    if (s == null || !s.isPaired) return;
    String? ftp;
    if (remote) {
      ftp = _ftpNorm(path);
    } else {
      final root = p.normalize(p.absolute(settings.sharedFolder));
      final x = p.normalize(p.absolute(path));
      if (x == root) {
        ftp = '/';
      } else if (p.isWithin(root, x)) {
        ftp = '/${p.split(p.relative(x, from: root)).join('/')}';
      }
    }
    if (ftp == null) return; // outside the shared folder: the peer cannot see it anyway
    s.notify({'type': 'refresh', 'owner': remote ? 'you' : 'me', 'path': ftp});
  }

  @override
  void onBundleRequest(Map<String, dynamic> m, Future<void> Function(Map<String, dynamic>) reply) async {
    final id = (m['id'] as String?) ?? '';
    var err = '';
    hub.setMirrorPhase(id, 'Preparing…');
    try {
      final zip = _jail(m['zip'] as String);
      final items = <Map<String, Object?>>[
        for (final i in (m['items'] as List)) {'path': _jail(i['path'] as String), 'isDir': i['isDir'] as bool, 'name': i['name'] as String}
      ];
      final part = '$zip.part';
      final task = await IsolateTask.spawn(packWorker, {'zip': part, 'items': items});
      final r = await task.result;
      if (r['t'] != 'done') throw WorkerError('other', 0, (r['msg'] as String?) ?? 'pack failed');
      await File(part).rename(zip);
    } catch (e, st) {
      err = e.toString();
      appLog.error('bundle', e, st, 'Packing bundle for peer failed');
    }
    hub.setMirrorPhase(id, '');
    await reply({'type': 'bundled', 'id': id, 'error': err});
  }

  @override
  void onUnbundleRequest(Map<String, dynamic> m, Future<void> Function(Map<String, dynamic>) reply) async {
    final id = (m['id'] as String?) ?? '';
    var err = '';
    hub.setMirrorPhase(id, 'Unpacking…');
    try {
      final zip = _jail(m['zip'] as String);
      final dest = _jail(m['dest'] as String);
      final task = await IsolateTask.spawn(unpackWorker, {'zip': zip, 'dest': dest});
      final r = await task.result;
      if (r['t'] != 'done') throw WorkerError('other', 0, (r['msg'] as String?) ?? 'unpack failed');
      try {
        File(zip).deleteSync();
      } catch (_) {}
      _folderChanged.add((remote: false, path: m['dest'] as String));
    } catch (e, st) {
      err = e.toString();
      appLog.error('bundle', e, st, 'Unpacking bundle from peer failed');
    }
    hub.setMirrorPhase(id, '');
    await reply({'type': 'unbundled', 'id': id, 'error': err});
  }

  /// FTP path -> local path inside the share; throws if it would escape.
  String _jail(String ftpPath) {
    final root = p.normalize(p.absolute(settings.sharedFolder));
    final rel = ftpPath.replaceAll('\\', '/').replaceAll(RegExp(r'^/+'), '');
    final full = p.normalize(p.join(root, rel));
    if (full != root && !p.isWithin(root, full)) throw const FormatException('Path escapes the shared folder');
    return full;
  }

  // ---- RunnerHost -------------------------------------------------------------------------

  @override
  int get limitBytesPerSec => settings.limitBytesPerSec;
  @override
  String get tempDir => _tempDir;

  @override
  void notifyPeer(TransferItem t, String state, {String error = ''}) {
    final s = _session;
    if (s == null || !s.isPaired) return;
    s.notify({
      'type': 'xfer',
      'id': t.id,
      'state': state,
      'name': t.name,
      'dir': t.outgoing ? 'up' : 'down',
      'total': t.total,
      'bytes': t.transferred,
      'percent': t.percent,
      'speed': t.speed,
      'eta': t.eta,
      'error': error,
      'phase': t.phase,
      'dest': t.outgoing ? t.destDir : '',
    });
  }

  @override
  void logError(TransferItem t, Object e, StackTrace st) {
    appLog.add(LogLevel.error, 'transfer', '${t.outgoing ? 'Upload' : 'Download'} "${t.name}" failed: $e', e is WorkerError && e.stack != null ? '${e.stack}\n--- UI side ---\n$st' : st);
    try {
      File(p.join(_logDir, 'transfers.log')).writeAsStringSync(
          '${DateTime.now().toIso8601String()} ${t.outgoing ? 'Outgoing' : 'Incoming'} ${t.name}\n$e\n\n',
          mode: FileMode.append);
    } catch (_) {}
  }

  String get logPath => p.join(_logDir, 'transfers.log');

  // ---- remote file operations (control FTP client) -----------------------------------------

  Future<List<FtpEntry>> listRemote(String path) async {
    final s = _session;
    if (s == null || !s.isPaired) throw StateError('Not paired');
    return s.use((c) => c.list(path));
  }

  Future<T> remote<T>(Future<T> Function(FtpClient c) op) {
    final s = _session;
    if (s == null || !s.isPaired) throw StateError('Not paired');
    return s.use(op);
  }

  String logText() {
    try {
      return File(logPath).readAsStringSync();
    } catch (_) {
      return '';
    }
  }

  String encodeInfo() => connection?.encode() ?? '';

  @override
  void dispose() {
    _streamIdle?.cancel();
    _evSub?.cancel();
    _finSub?.cancel();
    super.dispose();
  }

  // for tests
  @visibleForTesting
  static String jsonOf(Map m) => jsonEncode(m);
}
