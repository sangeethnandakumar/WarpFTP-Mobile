import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/format.dart';
import 'models.dart';

/// Live transfer activity (ours, mirrored from the peer, and third-party FTP clients).
class TransferHub extends ChangeNotifier {
  final List<TransferItem> items = []; // newest first
  final Map<String, TransferItem> _mirrors = {};
  final Map<String, TransferItem> _external = {};
  String root = '';
  final _finished = StreamController<TransferItem>.broadcast();
  Stream<TransferItem> get finished => _finished.stream;
  Timer? _tick;

  int get activeCount => items.where((i) => i.active).length;

  String resolve(String ftpPath) {
    final rel = ftpPath.trim().replaceAll(RegExp(r'^/+'), '');
    return rel.isEmpty ? root : p.join(root, rel);
  }

  void _changed() => notifyListeners();

  TransferItem beginManual({required String id, required String name, required String path, required bool outgoing, int total = 0, String dest = ''}) {
    final t = TransferItem(id: id, name: name, fullPath: path, outgoing: outgoing, total: total)..destDir = dest;
    items.insert(0, t);
    _changed();
    return t;
  }

  // ---- state updates ---------------------------------------------------------------------

  void setPhase(TransferItem t, String phase) {
    t.phase = phase;
    t.touch();
    _changed();
  }

  void setTotal(TransferItem t, int total) {
    t.total = total;
    t.touch();
  }

  void setState(TransferItem t, TState s) {
    if (s == TState.queued || s == TState.connecting) {
      t.phase = '';
      t.speed = 0;
      t.eta = 0;
      t.samples = 0;
      t.error = '';
    }
    if (s == TState.paused || s == TState.stopped) {
      t.speed = 0;
      t.eta = 0;
    }
    t.state = s;
    t.touch();
    _changed();
  }

  /// Applies a progress report: absolute bytes, smoothed speed (first 2 reports ignored), ETA.
  void update(TransferItem t, {required int bytes, required int total, required double rawSpeed}) {
    if (t.state == TState.paused || t.state == TState.stopped || t.state == TState.failed || t.state == TState.done) return;
    if (total > 0) {
      t.total = total;
      t.indeterminate = false;
      t.percent = (bytes * 100.0 / total).clamp(0, 100);
    }
    t.transferred = bytes;
    t.samples++;
    if (t.samples > 2 && rawSpeed > 0) {
      t.speed = ema(t.speed, rawSpeed);
      if (t.samples > 4) t.addSample(rawSpeed); // skip the start-up burst in the graph
    }
    if (t.speed > 0 && t.total > bytes) t.eta = (t.total - bytes) / t.speed;
    t.phase = '';
    final was = t.state;
    t.state = TState.running;
    t.touch();
    if (was != TState.running) _changed();
  }

  void complete(TransferItem t, bool ok, [String? error]) {
    t.indeterminate = false;
    t.speed = 0;
    t.eta = 0;
    if (ok) {
      t.percent = 100;
      if (t.total > 0) t.transferred = t.total;
      t.error = '';
    } else {
      t.error = (error == null || error.isEmpty) ? 'The transfer failed for an unknown reason.' : error;
    }
    t.phase = '';
    t.state = ok ? TState.done : TState.failed;
    t.touch();
    _changed();
    if (ok) _finished.add(t);
  }

  // ---- mirrors ---------------------------------------------------------------------------

  void setMirrorPhase(String id, String phase) {
    final m = _mirrors[id];
    if (m == null) return;
    m.phase = phase;
    m.state = TState.running;
    m.touch();
    _changed();
  }

  /// The peer reported progress on a transfer it runs: show the same live card here.
  void applyRemote(Map<String, dynamic> j) {
    final id = (j['id'] as String?) ?? '';
    if (id.isEmpty) return;
    String s(String k) => j[k] is String ? j[k] as String : '';
    double n(String k) => j[k] is num ? (j[k] as num).toDouble() : 0;
    final state = s('state');
    final theySend = s('dir') == 'up';
    var item = _mirrors[id];
    if (item == null) {
      item = TransferItem(id: id, name: s('name'), outgoing: !theySend, isMirror: true, total: n('total').toInt());
      _mirrors[id] = item;
      items.insert(0, item);
      _changed();
    }
    if (n('total') > 0) item.total = n('total').toInt();
    if (s('dest').isNotEmpty && theySend) item.destDir = resolve(s('dest'));
    final dest = s('dest');
    switch (state) {
      case 'done':
        item.transferred = n('bytes').toInt() > item.transferred ? n('bytes').toInt() : item.transferred;
        complete(item, true);
        return;
      case 'fail':
        complete(item, false, s('error'));
        return;
      case 'stop':
        item.speed = 0;
        item.eta = 0;
        item.state = TState.stopped;
        item.touch();
        _changed();
        return;
      case 'pause':
        item.speed = 0;
        item.eta = 0;
        item.state = TState.paused;
        item.touch();
        _changed();
        return;
      case 'start':
        item.state = TState.queued;
        item.touch();
        _changed();
        return;
      case 'phase':
        item.speed = 0;
        item.eta = 0;
        item.phase = s('phase');
        item.state = TState.running;
        item.touch();
        _changed();
        return;
    }
    if (n('percent') >= 0 && j['percent'] is num) {
      item.indeterminate = false;
      item.percent = n('percent').clamp(0, 100).toDouble();
    }
    final wasRunning = item.state == TState.running;
    item.phase = '';
    item.transferred = n('bytes').toInt();
    item.speed = n('speed');
    item.eta = n('eta');
    item.state = TState.running;
    if (item.speed > 0) item.addSample(item.speed);
    item.touch();
    if (!wasRunning) _changed();
    if (dest.isEmpty && theySend) {} // keep analyzer quiet about unused
  }

  // ---- third-party FTP clients ------------------------------------------------------------

  void beginExternal(String eventId, bool outgoing, String ftpPath) {
    final t = TransferItem(
      id: 'ext$eventId',
      name: p.posix.basename(ftpPath),
      fullPath: resolve(ftpPath),
      outgoing: outgoing,
      isMirror: true,
      manual: false,
    )..state = TState.running;
    _external[eventId] = t;
    items.insert(0, t);
    _tick ??= Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    _changed();
  }

  void endExternal(String eventId, bool ok) {
    final t = _external.remove(eventId);
    if (t == null) return;
    try {
      final len = File(t.fullPath).lengthSync();
      if (len > 0) t.transferred = len;
    } catch (_) {}
    complete(t, ok, ok ? null : 'The transfer was interrupted.');
    if (_external.isEmpty) {
      _tick?.cancel();
      _tick = null;
    }
  }

  void _poll() {
    for (final t in _external.values) {
      try {
        t.transferred = File(t.fullPath).lengthSync();
        t.touch();
      } catch (_) {}
    }
  }

  // ---- list maintenance --------------------------------------------------------------------

  void clearFinished() {
    items.removeWhere((i) {
      if (i.active) return false;
      _mirrors.remove(i.id);
      return true;
    });
    _changed();
  }

  void remove(TransferItem t) {
    items.remove(t);
    _mirrors.remove(t.id);
    _changed();
  }

  void markAllPaused() {
    for (final t in items.where((i) => i.active && !i.isMirror)) {
      t.state = TState.paused;
      t.speed = 0;
      t.eta = 0;
      t.touch();
    }
    _changed();
  }

  @override
  void dispose() {
    _tick?.cancel();
    _finished.close();
    super.dispose();
  }
}
