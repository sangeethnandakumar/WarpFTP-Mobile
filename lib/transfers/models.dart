import 'package:flutter/foundation.dart';

import '../core/format.dart';

enum TState { queued, connecting, running, paused, stopped, failed, done }

/// One transfer card. Own transfers have controls; mirrors (run by the peer) are read-only.
class TransferItem extends ChangeNotifier {
  final String id;
  final String name;
  final String fullPath;
  final bool outgoing; // we send
  final bool isMirror;
  final bool manual; // progress reported by an FTP worker (vs size-only external)
  final DateTime started = DateTime.now();
  String destDir = '';

  TState state = TState.queued;
  String phase = '';
  String error = '';
  double percent = 0;
  bool indeterminate = true;
  int total = 0;
  int transferred = 0;
  double speed = 0;
  double eta = 0;
  final List<double> history = [];
  int samples = 0;

  TransferItem({
    required this.id,
    required this.name,
    this.fullPath = '',
    required this.outgoing,
    this.isMirror = false,
    this.manual = true,
    this.total = 0,
  });

  bool get active =>
      state == TState.queued || state == TState.connecting || state == TState.running || state == TState.paused;

  /// Packing / unpacking / connecting: no byte progress to show, the bar marquees.
  bool get busy => (phase.isNotEmpty && (state == TState.running || state == TState.connecting)) || state == TState.connecting;

  String get status {
    if (phase.isNotEmpty && (state == TState.running || state == TState.connecting)) return phase;
    return switch (state) {
      TState.queued => 'Queued',
      TState.connecting => 'Connecting…',
      TState.running => 'Transferring',
      TState.paused => 'Paused',
      TState.stopped => 'Stopped',
      TState.failed => 'Failed',
      TState.done => 'Completed',
    };
  }

  String get sizeText => total > 0
      ? '${formatSize(transferred)} of ${formatSize(total)}'
      : transferred > 0
          ? formatSize(transferred)
          : '';
  String get percentText => (indeterminate && state != TState.done) ? '' : '${percent.round()}%';
  String get speedText => state == TState.running ? formatSpeed(speed) : '';
  String get etaText => state == TState.running && eta > 0 ? 'ETA ${formatEta(eta)}' : '';
  bool get showGraph => history.length > 2 && (state == TState.running || state == TState.paused);

  bool get canPause => !isMirror && (state == TState.running || state == TState.connecting || state == TState.queued);
  bool get canResume => !isMirror && state == TState.paused;
  bool get canStop => !isMirror && active;
  bool get canRetry => !isMirror && (state == TState.failed || state == TState.stopped);

  void addSample(double bps) {
    history.add(bps);
    if (history.length > 90) history.removeAt(0);
  }

  void touch() => notifyListeners();
}
