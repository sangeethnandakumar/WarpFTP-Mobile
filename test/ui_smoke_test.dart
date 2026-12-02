import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warpftp/app_state.dart';
import 'package:warpftp/core/format.dart';
import 'package:warpftp/main.dart';
import 'package:warpftp/transfers/models.dart';
import 'package:warpftp/ui/transfers_page.dart';

void main() {
  test('formatters match the desktop app', () {
    expect(formatSize(0), '0 B');
    expect(formatSize(1536), '1.5 KB');
    expect(formatSize(5 * 1024 * 1024), '5 MB');
    expect(formatSize(3 * 1024 * 1024 * 1024 + 512 * 1024 * 1024), '3.5 GB');
    expect(formatSpeed(640000), '5.1 Mb/s');
    expect(formatSpeed(50000), '400 Kb/s');
    expect(formatEta(65), '1:05');
    expect(formatEta(3725), '1:02:05');
    expect(mbpsToKBps(5), 625);
    expect(ema(0, 100), 100);
    expect(ema(100, 200), closeTo(140, 1e-9));
    expect(validateName('a:b'), isNotNull);
    expect(validateName('ok name.txt'), isNull);
  });

  testWidgets('app shell, share page, settings and a live transfer card render', (tester) async {
    SharedPreferences.setMockInitialValues({'onboarded': true});
    final base = await Directory.systemTemp.createTemp('warp_ui');
    final app = AppState()..lanOverride = '127.0.0.1';
    await tester.runAsync(() => app.init(baseDir: base.path));
    await tester.pumpWidget(WarpApp(app: app));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('WarpFTP'), findsWidgets);
    expect(find.text('Scan QR Code'), findsOneWidget);
    // Files / Transfers hidden until paired
    expect(find.text('Files'), findsNothing);
    expect(find.text('Transfers'), findsNothing);

    await tester.runAsync(app.startServer);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('Stop Server'), findsOneWidget);

    await tester.tap(find.text('Settings'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('No Speed Limit'), findsOneWidget);

    // a running transfer card with graph
    final t = TransferItem(id: 'x', name: 'movie.mkv', outgoing: true, total: 1000)
      ..state = TState.running
      ..indeterminate = false
      ..percent = 42
      ..transferred = 420
      ..speed = 640000
      ..eta = 65
      ..history.addAll([600000, 640000, 700000, 650000, 660000]);
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: TransferCard(app: app, item: t))));
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text('movie.mkv'), findsOneWidget);
    expect(find.textContaining('42%'), findsOneWidget);
    expect(find.textContaining('ETA 1:05'), findsOneWidget);
    expect(find.byIcon(CupertinoIcons.pause_circle), findsOneWidget);
    t.state = TState.failed;
    t.error = 'The connection to the other device was lost.';
    t.touch();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byIcon(CupertinoIcons.arrow_clockwise_circle), findsOneWidget);
    expect(find.textContaining('connection'), findsWidgets);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(app.stopServer);
  });
}
