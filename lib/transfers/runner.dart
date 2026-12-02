import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../ftp/ftp_client.dart';
import '../protocol/pair_session.dart';
import 'hub.dart';
import 'models.dart';
import 'worker.dart';
import 'zip.dart';

abstract class RunnerHost {
  PairSession? get session;
  TransferHub get hub;
  int get limitBytesPerSec;
  String get tempDir;
  void notifyPeer(TransferItem t, String state, {String error = ''});
  void logError(TransferItem t, Object e, StackTrace st);
}

typedef _Work = Future<void> Function(TransferItem item, bool resume, _JobCtl ctl);

class _JobCtl {
  final CancelToken cancel = CancelToken();
  IsolateTask? task;
  bool pauseRequested = false;
}

class _Job {
  final TransferItem item;
  final _Work work;
  _JobCtl? ctl;
  bool started = false;
  _Job(this.item, this.work);
}

String newTransferId() {
  final r = Random.secure();
  return List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

/// Runs transfers to and from the paired device: 4 concurrent slots, pause / resume / stop / retry.
/// Each transfer opens its own FTP connection inside a worker isolate.
class TransferRunner {
  final RunnerHost host;
  static const slots = 4;
  int _free = slots;
  final List<Completer<void>> _waiters = [];
  final Map<TransferItem, _Job> _jobs = {};

  TransferRunner(this.host);

  TransferHub get _hub => host.hub;

  Future<void> _acquire(CancelToken c) async {
    if (_free > 0) {
      _free--;
      return;
    }
    final w = Completer<void>();
    _waiters.add(w);
    c.onCancel(() {
      if (_waiters.remove(w) && !w.isCompleted) w.completeError(CancelledException());
    });
    await w.future;
  }

  void _release() {
    if (_waiters.isNotEmpty) {
      _waiters.removeAt(0).complete();
    } else {
      _free++;
    }
  }

  // ---- public API --------------------------------------------------------------------------

  void upload(String localPath, bool isDir, String remoteDir, String name) {
    final remote = '${remoteDir.endsWith('/') ? remoteDir.substring(0, remoteDir.length - 1) : remoteDir}/$name';
    _start(name, localPath, true, remoteDir, (item, resume, ctl) async {
      int total = 0;
      if (!isDir) total = await File(localPath).length();
      await _runWorker(item, ctl, isDir ? 'upDir' : 'upFile', local: localPath, remote: remote, resume: resume, total: total);
    });
  }

  void download(String remotePath, bool isDir, String localDir, String name, int size) {
    final local = p.join(localDir, name);
    _start(name, local, false, localDir, (item, resume, ctl) async {
      await Directory(localDir).create(recursive: true);
      await _runWorker(item, ctl, isDir ? 'downDir' : 'downFile', local: local, remote: remotePath, resume: resume, total: isDir ? 0 : size);
    }, total: isDir ? 0 : size);
  }

  /// Several items travel as one internal zip: packed here, unpacked by the peer.
  void uploadMany(List<BundleItem> items, String remoteDir) {
    if (items.isEmpty) return;
    if (items.length == 1) {
      upload(items.first.path, items.first.isDir, remoteDir, items.first.name);
      return;
    }
    _start('${items.length} items', '', true, remoteDir, (item, resume, ctl) async {
      final zip = p.join(host.tempDir, bundleZipName(item.id));
      if (!resume || !File(zip).existsSync()) {
        _hub.setPhase(item, 'Preparing…');
        host.notifyPeer(item, 'phase');
        await _pack(item, ctl, zip, items);
      }
      _hub.setTotal(item, await File(zip).length());
      final remoteZip = '${remoteDir.endsWith('/') ? remoteDir.substring(0, remoteDir.length - 1) : remoteDir}/${bundleZipName(item.id)}';
      _hub.setPhase(item, '');
      await _runWorker(item, ctl, 'upFile', local: zip, remote: remoteZip, resume: resume, total: item.total);
      _hub.setPhase(item, 'Finishing…');
      host.notifyPeer(item, 'phase');
      final s = host.session;
      if (s == null) throw StateError('Not paired');
      final err = await s.rpc(item.id, {'type': 'unbundle', 'id': item.id, 'zip': remoteZip, 'dest': remoteDir}, ctl.cancel);
      if (err.isNotEmpty) throw WorkerError("other", 0, err);
      try {
        File(zip).deleteSync();
      } catch (_) {}
    });
  }

  void downloadMany(List<({String remotePath, bool isDir, String name, int size})> items, String localDir) {
    if (items.isEmpty) return;
    if (items.length == 1) {
      final i = items.first;
      download(i.remotePath, i.isDir, localDir, i.name, i.size);
      return;
    }
    _start('${items.length} items', '', false, localDir, (item, resume, ctl) async {
      final s = host.session;
      if (s == null) throw StateError('Not paired');
      final remoteZip = '/${bundleZipName(item.id)}';
      final zip = p.join(host.tempDir, bundleZipName(item.id));
      var needBundle = true;
      if (resume) {
        final sz = await s.use((c) => c.size(remoteZip));
        needBundle = sz == null;
      }
      if (needBundle) {
        _hub.setPhase(item, 'Preparing…');
        host.notifyPeer(item, 'phase');
        final err = await s.rpc(item.id, {
          'type': 'bundle',
          'id': item.id,
          'zip': remoteZip,
          'items': [for (final i in items) {'path': i.remotePath, 'isDir': i.isDir, 'name': i.name}]
        }, ctl.cancel);
        if (err.isNotEmpty) throw WorkerError("other", 0, err);
      }
      final size = await s.use((c) => c.size(remoteZip));
      if (size == null) throw FtpException(550, 'bundle missing');
      _hub.setTotal(item, size);
      _hub.setPhase(item, '');
      await _runWorker(item, ctl, 'downFile', local: zip, remote: remoteZip, resume: resume, total: size);
      _hub.setPhase(item, 'Finishing…');
      host.notifyPeer(item, 'phase');
      await _unpack(item, ctl, zip, localDir);
      try {
        File(zip).deleteSync();
      } catch (_) {}
      try {
        await s.use((c) => c.deleteFile(remoteZip));
      } catch (_) {}
    });
  }

  void pause(TransferItem item) {
    final j = _jobs[item];
    if (j == null) return;
    final c = j.ctl;
    if (c != null) {
      c.pauseRequested = true;
      c.cancel.cancel();
      c.task?.cancel();
    } else {
      _hub.setState(item, TState.paused);
      host.notifyPeer(item, 'pause');
    }
  }

  void resume(TransferItem item) {
    final j = _jobs[item];
    if (j == null || item.state != TState.paused) return;
    _run(j);
  }

  void stop(TransferItem item) {
    final j = _jobs[item];
    if (j == null) return;
    final c = j.ctl;
    if (c != null) {
      c.pauseRequested = false;
      c.cancel.cancel();
      c.task?.cancel();
    } else {
      _hub.setState(item, TState.stopped);
      host.notifyPeer(item, 'stop');
    }
  }

  void retry(TransferItem item) {
    final j = _jobs[item];
    if (j == null || !(item.state == TState.failed || item.state == TState.stopped)) return;
    _run(j);
  }

  /// After the same peer pairs again, continue what was paused when the link dropped.
  void resumeAllPaused() {
    for (final j in _jobs.values.toList()) {
      if (j.item.state == TState.paused && j.ctl == null) _run(j);
    }
  }

  bool owns(TransferItem item) => _jobs.containsKey(item);

  /// Cancels everything (peer gone). Running transfers become Paused so they can resume later.
  void pauseAll(String reason) {
    for (final j in _jobs.values.toList()) {
      final c = j.ctl;
      if (c != null) {
        c.pauseRequested = true;
        c.cancel.cancel();
        c.task?.cancel();
      } else if (j.item.active) {
        _hub.setState(j.item, TState.paused);
      }
    }
  }

  // ---- machinery ---------------------------------------------------------------------------

  void _start(String name, String path, bool outgoing, String dest, _Work work, {int total = 0}) {
    final id = newTransferId();
    final item = _hub.beginManual(id: id, name: name, path: path, outgoing: outgoing, total: total, dest: dest);
    final job = _Job(item, work);
    _jobs[item] = job;
    host.notifyPeer(item, 'start');
    _run(job);
  }

  Future<void> _run(_Job job) async {
    final item = job.item;
    if (job.ctl != null) return;
    final ctl = _JobCtl();
    job.ctl = ctl;
    final resume = job.started;
    _hub.setState(item, TState.queued);
    var hasSlot = false;
    // free the job + slot *before* publishing the final state so an immediate Resume is not ignored
    void release() {
      job.ctl = null;
      if (hasSlot) {
        hasSlot = false;
        _release();
      }
    }

    try {
      await _acquire(ctl.cancel);
      hasSlot = true;
      ctl.cancel.throwIfCancelled();
      _hub.setState(item, TState.connecting);
      if (host.session == null || !host.session!.isPaired) throw StateError('Not paired');
      job.started = true;
      await job.work(item, resume, ctl);
      release();
      _hub.complete(item, true);
      host.notifyPeer(item, 'done');
    } catch (e, st) {
      release();
      if (e is CancelledException || ctl.cancel.isCancelled) {
        final paused = ctl.pauseRequested;
        _hub.setState(item, paused ? TState.paused : TState.stopped);
        host.notifyPeer(item, paused ? 'pause' : 'stop');
      } else {
        final text = describeError(e);
        host.logError(item, e, st);
        _hub.complete(item, false, text);
        host.notifyPeer(item, 'fail', error: text);
      }
    } finally {
      release();
    }
  }

  Future<void> _runWorker(TransferItem item, _JobCtl ctl, String kind,
      {required String local, required String remote, required bool resume, int total = 0}) async {
    final s = host.session;
    if (s == null || !s.isPaired) throw StateError('Not paired');
    ctl.cancel.throwIfCancelled();
    final task = await IsolateTask.spawn(transferWorker, {
      'kind': kind,
      'host': s.peerHost,
      'port': s.peerFtpPort,
      'user': s.peerFtpUser,
      'pass': s.peerFtpPass,
      'local': local,
      'remote': remote,
      'limit': host.limitBytesPerSec,
      'resume': resume,
      'total': total,
    }, onMessage: (m) {
      if (m['t'] == 'p') {
        _hub.update(item, bytes: m['bytes'] as int, total: m['total'] as int, rawSpeed: (m['speed'] as num).toDouble());
        _notifyThrottled(item);
      }
    });
    ctl.task = task;
    if (ctl.cancel.isCancelled) task.cancel();
    final r = await task.result;
    ctl.task = null;
    switch (r['t']) {
      case 'done':
        return;
      case 'cancelled':
        throw CancelledException();
      default:
        throw WorkerError(r['kind'] as String, r['code'] as int, r['msg'] as String, r['stack'] as String?);
    }
  }

  Future<void> _pack(TransferItem item, _JobCtl ctl, String zip, List<BundleItem> items) async {
    final task = await IsolateTask.spawn(packWorker, {
      'zip': zip,
      'items': [for (final i in items) {'path': i.path, 'isDir': i.isDir, 'name': i.name}],
    }, onMessage: (m) {
      if (m['t'] == 'phase') _hub.setPhase(item, 'Preparing ${m['i']} of ${m['n']}');
    });
    ctl.task = task;
    if (ctl.cancel.isCancelled) task.cancel();
    final r = await task.result;
    ctl.task = null;
    if (r['t'] == 'cancelled') {
      try {
        File(zip).deleteSync();
      } catch (_) {}
      throw CancelledException();
    }
    if (r['t'] != 'done') throw WorkerError(r['kind'] as String, 0, r['msg'] as String);
  }

  Future<void> _unpack(TransferItem item, _JobCtl ctl, String zip, String dest) async {
    final task = await IsolateTask.spawn(unpackWorker, {'zip': zip, 'dest': dest});
    ctl.task = task;
    ctl.cancel.onCancel(() => task.cancel(kill: true));
    final r = await task.result;
    ctl.task = null;
    if (ctl.cancel.isCancelled) throw CancelledException();
    if (r['t'] != 'done') throw WorkerError(r['kind'] as String, 0, r['msg'] as String);
  }

  final Map<String, int> _lastNotify = {};
  void _notifyThrottled(TransferItem item) {
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - (_lastNotify[item.id] ?? 0) >= 400) {
      _lastNotify[item.id] = now;
      host.notifyPeer(item, 'progress');
    }
  }
}

class WorkerError implements Exception {
  final String kind;
  final int code;
  final String msg;
  final String? stack;
  WorkerError(this.kind, this.code, this.msg, [this.stack]);
  @override
  String toString() => msg;
}

/// Turns an exception into a sentence a person can act on (mirrors the desktop wording).
String describeError(Object e) {
  String msg = e.toString();
  String reason;
  if (e is WorkerError) {
    msg = e.msg;
    final low = msg.toLowerCase();
    switch (e.kind) {
      case 'fs':
        if (e.code == 5 || e.code == 13 || low.contains('permission denied') || low.contains('access is denied')) {
          reason = 'Access was denied. This device would not let WarpFTP read or write that location.';
        } else if (e.code == 2 || e.code == 3 || low.contains('no such file') || low.contains('cannot find')) {
          reason = 'The file or folder no longer exists (it may have been moved or deleted).';
        } else if (e.code == 28 || e.code == 112 || low.contains('no space') || low.contains('not enough space')) {
          reason = 'There is not enough free disk space.';
        } else if (e.code == 32 || e.code == 33 || low.contains('being used by another process')) {
          reason = 'The file is open in another program. Close it and retry.';
        } else {
          reason = 'A file error occurred on this device.';
        }
      case 'timeout':
        reason = 'The other device stopped responding (timed out).';
      case 'ftp':
        reason = e.code == 550
            ? 'The other device refused it: file not found or not allowed.'
            : e.code >= 500
                ? 'The other device rejected the request (${e.code}).'
                : e.code == 452
                    ? 'There is not enough free disk space on the other device.'
                    : 'The other device reported an error (${e.code}).';
      case 'net':
        reason = 'The connection to the other device was lost.';
      default:
        reason = e.kind == 'other' ? 'Transfer failed' : 'Transfer failed';
    }
    return '$reason\n$msg';
  }
  if (e is StateError && msg.contains('Not paired')) return 'Not connected to the other device.';
  if (e is TimeoutException) return 'The other device stopped responding (timed out).\n$msg';
  if (e is FtpException) {
    return (e.code == 550 ? 'The other device refused it: file not found or not allowed.' : 'The other device rejected the request (${e.code}).') + '\n$msg';
  }
  if (e is SocketException) return 'The connection to the other device was lost.\n$msg';
  if (e is FileSystemException) return 'A file error occurred on this device.\n$msg';
  return '${e.runtimeType}: $msg';
}
