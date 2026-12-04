import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:warpftp/app_state.dart';
import 'package:warpftp/protocol/connection_info.dart';
import 'package:warpftp/transfers/models.dart';
import 'package:warpftp/transfers/zip.dart';

Future<AppState> makePeer(String name, int port) async {
  SharedPreferences.setMockInitialValues({'port': port, 'deviceName': name, 'speedLimitMbps': 10000.0, 'noSpeedLimit': true});
  final base = await Directory.systemTemp.createTemp('warp_$name');
  final a = AppState()..lanOverride = '127.0.0.1';
  await a.init(baseDir: base.path);
  return a;
}

Future<void> until(bool Function() cond, {int seconds = 30, String what = ''}) async {
  final end = DateTime.now().add(Duration(seconds: seconds));
  while (!cond()) {
    if (DateTime.now().isAfter(end)) fail('timeout waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

Future<File> mk(String path, int size, {int seed = 1}) async {
  final f = File(path)..createSync(recursive: true);
  final r = Random(seed);
  final raf = f.openSync(mode: FileMode.write);
  var left = size;
  while (left > 0) {
    final n = min(left, 1 << 18);
    raf.writeFromSync(Uint8List.fromList(List.generate(n, (_) => r.nextInt(256))));
    left -= n;
  }
  raf.closeSync();
  return f;
}

void main() {
  late AppState a, b;

  setUp(() async {
    a = await makePeer('PC', 2300);
    b = await makePeer('Phone', 2400);
    await a.startServer();
    await b.startServer();
  });

  tearDown(() async {
    await a.stopServer();
    await b.stopServer();
  });

  test('connection string round trip with the documented sample', () {
    const sample = 'eyJob3N0IjoiMTkyLjE2OC4xLjIwIiwicG9ydCI6MjEyMSwidXNlciI6IndhcnAiLCJwYXNzIjoiYTFiMmMzZDQiLCJ3cyI6MjEyMn0=';
    final i = ConnectionInfo.tryDecode('  $sample\n')!;
    expect((i.host, i.port, i.user, i.pass, i.wsPort), ('192.168.1.20', 2121, 'warp', 'a1b2c3d4', 2122));
    expect(i.encode(), sample);
    expect(ConnectionInfo.tryDecode('garbage'), isNull);
  });

  test('pairing in both directions, 8 hex password, ports', () async {
    expect(RegExp(r'^[0-9a-f]{8}$').hasMatch(a.connection!.pass), true);
    expect(a.connection!.wsPort, greaterThan(a.connection!.port));
    await b.connect(a.connection!);
    await until(() => a.isPaired && b.isPaired, what: 'both paired');
    expect(a.peerName, 'Phone');
    expect(b.peerName, 'PC');
    await b.disconnect();
    await until(() => !a.isPaired, what: 'a unpaired');
    expect(a.lastEnd, contains('disconnected'));
    // other direction
    await a.connect(b.connection!);
    await until(() => a.isPaired && b.isPaired, what: 'paired again');
  });

  test('refresh messages travel both ways; unknown types and bad paths are ignored', () async {
    await b.connect(a.connection!);
    await until(() => a.isPaired && b.isPaired, what: 'paired');
    final seenA = <({bool remote, String path})>[], seenB = <({bool remote, String path})>[];
    final subA = a.folderChanged.listen(seenA.add), subB = b.folderChanged.listen(seenB.add);

    // b changed something inside a's share (b's remote pane): a must refresh its local folder
    b.announceDirChanged(remote: true, path: '/docs/');
    await until(() => seenA.any((e) => !e.remote && e.path == p.join(a.sharedFolder, 'docs')), what: 'a refreshes /docs');

    // a changed its own folder: b must refresh its remote pane at the same FTP path
    final dir = p.join(a.sharedFolder, 'x', 'y');
    Directory(dir).createSync(recursive: true);
    a.announceDirChanged(remote: false, path: dir);
    await until(() => seenB.any((e) => e.remote && e.path == '/x/y'), what: 'b refreshes /x/y');

    // a folder outside the share is never announced; unknown commands are ignored without breaking the link
    final before = seenB.length;
    a.announceDirChanged(remote: false, path: Directory.systemTemp.path);
    a.session!.notify({'type': 'no-such-type', 'k': 1});
    a.session!.notify({'type': 'refresh', 'owner': 'you', 'path': '/../../etc'}); // escapes b's share: must not crash
    a.session!.notify({'type': 'refresh', 'owner': 'nobody', 'path': '/x'});
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(seenB.length, before);
    expect(a.isPaired && b.isPaired, true);
    await subA.cancel();
    await subB.cancel();
  });

  test('GET /stream serves ranges, rejects bad keys and traversal, and the peer can build the URL', () async {
    final data = (await mk(p.join(b.sharedFolder, 'Movies', 'a.mp4'), 5000, seed: 7)).readAsBytesSync();
    await a.connect(b.connection!);
    await until(() => a.isPaired && b.isPaired, what: 'paired');

    // hello carried ws + pass, so a can build the URL to b's /stream
    expect(a.canStreamFromPeer, true);
    final uri = a.streamUri('/Movies/a.mp4')!;
    expect((uri.scheme, uri.host, uri.port, uri.path), ('http', '127.0.0.1', b.connection!.wsPort, '/stream'));
    expect(uri.queryParameters, {'key': b.connection!.pass, 'path': '/Movies/a.mp4'});

    final http = HttpClient();
    Future<(HttpClientResponse, List<int>)> get(Uri u, {String? range, String method = 'GET'}) async {
      final req = await http.openUrl(method, u);
      if (range != null) req.headers.set('range', range);
      final res = await req.close();
      final body = <int>[];
      await for (final c in res) {
        body.addAll(c);
      }
      return (res, body);
    }

    var (r, body) = await get(uri, range: 'bytes=0-99');
    expect(r.statusCode, 206);
    expect(r.headers.value('content-range'), 'bytes 0-99/5000');
    expect(r.headers.value('accept-ranges'), 'bytes');
    expect(body, data.sublist(0, 100));

    (r, body) = await get(uri, range: 'bytes=4900-');
    expect((r.statusCode, r.headers.value('content-range')), (206, 'bytes 4900-4999/5000'));
    expect(body, data.sublist(4900));

    (r, body) = await get(uri, range: 'bytes=-10'); // the last 10 bytes
    expect(r.statusCode, 206);
    expect(body, data.sublist(4990));

    (r, body) = await get(uri); // no Range: the whole file
    expect((r.statusCode, body.length), (200, 5000));
    expect(r.headers.value('content-type'), 'video/mp4');
    (r, body) = await get(uri, method: 'HEAD');
    expect((r.statusCode, r.contentLength, body.length), (200, 5000, 0));

    (r, _) = await get(uri, range: 'bytes=6000-');
    expect((r.statusCode, r.headers.value('content-range')), (416, 'bytes */5000'));

    Uri urlFor(String key, String path) => uri.replace(queryParameters: {'key': key, 'path': path});
    expect((await get(urlFor('wrong', '/Movies/a.mp4'))).$1.statusCode, 401);
    expect((await get(urlFor(b.connection!.pass, '/../secret.txt'))).$1.statusCode, 403);
    expect((await get(urlFor(b.connection!.pass, '/Movies/.hidden'))).$1.statusCode, 403);
    expect((await get(urlFor(b.connection!.pass, '/Movies/missing.mp4'))).$1.statusCode, 404);
    expect((await get(uri, method: 'POST')).$1.statusCode, 405);
    http.close(force: true);
  });

  test('wrong key -> rejected, second peer -> already paired', () async {
    final bad = ConnectionInfo(a.connection!.host, a.connection!.port, 'warp', 'deadbeef', a.connection!.wsPort);
    await expectLater(b.connect(bad), throwsA(contains('rejected')));
    await b.connect(a.connection!);
    await until(() => a.isPaired, what: 'paired');
    final c = await makePeer('Third', 2500);
    await c.startServer();
    await expectLater(c.connect(a.connection!), throwsA(contains('already paired')));
    await c.stopServer();
  });

  test('single file and folder transfers both ways, byte exact', () async {
    await b.connect(a.connection!);
    await until(() => a.isPaired && b.isPaired);
    final src = await mk('${b.sharedFolder}/movie.bin', 6 * 1024 * 1024 + 7);
    // b (phone) downloads nothing yet: a downloads b's file
    a.runner.download('/movie.bin', false, '${a.sharedFolder}/in', 'movie.bin', src.lengthSync());
    await until(() => a.hub.items.any((i) => i.state == TState.done && i.name == 'movie.bin'), what: 'download');
    expect(await File('${a.sharedFolder}/in/movie.bin').readAsBytes(), await src.readAsBytes());
    // mirror card on b with flipped direction, done
    await until(() => b.hub.items.any((i) => i.isMirror && i.name == 'movie.bin' && i.state == TState.done), what: 'mirror done');
    expect(b.hub.items.firstWhere((i) => i.isMirror).outgoing, true); // b is sending

    // folder upload a -> b
    await mk('${a.sharedFolder}/proj/x.txt', 100, seed: 3);
    await mk('${a.sharedFolder}/proj/sub/y.bin', 2 * 1024 * 1024, seed: 4);
    Directory('${a.sharedFolder}/proj/empty').createSync(recursive: true);
    a.runner.upload('${a.sharedFolder}/proj', true, '/dst', 'proj');
    await until(() => a.hub.items.any((i) => i.name == 'proj' && i.state == TState.done), what: 'dir upload');
    expect(await File('${b.sharedFolder}/dst/proj/sub/y.bin').readAsBytes(), await File('${a.sharedFolder}/proj/sub/y.bin').readAsBytes());
    expect(Directory('${b.sharedFolder}/dst/proj/empty').existsSync(), true);

    // folder download b <- a
    b.runner.download('/proj', true, '${b.sharedFolder}/got', 'proj', 0);
    await until(() => b.hub.items.any((i) => !i.isMirror && i.name == 'proj' && i.state == TState.done), what: 'dir download');
    expect(await File('${b.sharedFolder}/got/proj/x.txt').readAsBytes(), await File('${a.sharedFolder}/proj/x.txt').readAsBytes());
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('20-file bundle up and down, implicit zip invisible', () async {
    await b.connect(a.connection!);
    await until(() => a.isPaired && b.isPaired);
    final items = <BundleItem>[];
    for (var i = 0; i < 20; i++) {
      final f = await mk('${a.sharedFolder}/src/f$i.dat', 50000 + i * 777, seed: i);
      items.add(BundleItem(f.path, false, 'f$i.dat'));
    }
    await mk('${a.sharedFolder}/src/dir/inner.txt', 321, seed: 99);
    items.add(BundleItem('${a.sharedFolder}/src/dir', true, 'dir'));
    a.runner.uploadMany(items, '/bundled');
    await until(() => a.hub.items.any((i) => i.name == '21 items' && i.state == TState.done), what: 'bundle up');
    for (var i = 0; i < 20; i++) {
      expect(await File('${b.sharedFolder}/bundled/f$i.dat').readAsBytes(), await File('${a.sharedFolder}/src/f$i.dat').readAsBytes());
    }
    expect(File('${b.sharedFolder}/bundled/dir/inner.txt').existsSync(), true);
    expect(Directory('${b.sharedFolder}/bundled').listSync().any((e) => e.path.contains('.warpftp')), false);
    // phase mirror was seen on b
    // download bundle: b pulls 3 items from a's share
    b.runner.downloadMany([
      (remotePath: '/src/f1.dat', isDir: false, name: 'f1.dat', size: 0),
      (remotePath: '/src/f2.dat', isDir: false, name: 'f2.dat', size: 0),
      (remotePath: '/src/dir', isDir: true, name: 'dir', size: 0),
    ], '${b.sharedFolder}/pulled');
    await until(() => b.hub.items.any((i) => !i.isMirror && i.name == '3 items' && i.state == TState.done), what: 'bundle down');
    expect(await File('${b.sharedFolder}/pulled/f2.dat').readAsBytes(), await File('${a.sharedFolder}/src/f2.dat').readAsBytes());
    expect(File('${b.sharedFolder}/pulled/dir/inner.txt').existsSync(), true);
    // remote zip cleaned up
    expect(Directory(a.sharedFolder).listSync().any((e) => e.path.contains('.warpftp-bundle')), false);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('pause then resume continues, never restarts at 0, hash intact', () async {
    a.settings.noSpeedLimit = false;
    a.settings.speedLimitMbps = 40; // ~5 MB/s so we can pause mid-way
    await b.connect(a.connection!);
    await until(() => a.isPaired && b.isPaired);
    final src = await mk('${b.sharedFolder}/big.bin', 20 * 1024 * 1024, seed: 5);
    a.runner.download('/big.bin', false, '${a.sharedFolder}/dl', 'big.bin', src.lengthSync());
    final item = a.hub.items.firstWhere((i) => i.name == 'big.bin' && !i.isMirror);
    await until(() => item.transferred > 4 * 1024 * 1024, what: 'some progress');
    a.runner.pause(item);
    await until(() => item.state == TState.paused, what: 'paused');
    await until(() => b.hub.items.any((i) => i.isMirror && i.state == TState.paused), what: 'mirror paused');
    final at = item.transferred;
    expect(at, greaterThan(0));
    a.settings.noSpeedLimit = true;
    var minAfter = 1 << 62;
    item.addListener(() {
      if (item.state == TState.running && item.transferred < minAfter) minAfter = item.transferred;
    });
    a.runner.resume(item);
    await until(() => item.state == TState.done, what: 'done');
    expect(minAfter, greaterThanOrEqualTo(at)); // bar never goes back to 0
    expect(await File('${a.sharedFolder}/dl/big.bin').readAsBytes(), await src.readAsBytes());
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('zip-slip entries are rejected', () async {
    final tmp = await Directory.systemTemp.createTemp('zs');
    final evil = File('${tmp.path}/evil.zip');
    final w = await ZipWriter.create(evil.path);
    final src = File('${tmp.path}/a.txt')..writeAsStringSync('hi');
    await w.addFile('../escaped.txt', src);
    await w.addFile('ok/inside.txt', src);
    await w.close();
    final dest = '${tmp.path}/dest';
    await extractBundle(evil.path, dest);
    expect(File('${tmp.path}/escaped.txt').existsSync(), false);
    expect(File('$dest/ok/inside.txt').readAsStringSync(), 'hi');
  });

  test('peer vanishing is detected within ~9 s', () async {
    await b.connect(a.connection!);
    await until(() => a.isPaired && b.isPaired);
    // kill b's servers abruptly without bye
    await b.stopServer();
    await until(() => !a.isPaired, seconds: 15, what: 'a notices');
  });
}
