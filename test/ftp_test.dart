import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:warpftp/ftp/entry.dart';
import 'package:warpftp/ftp/ftp_client.dart';
import 'package:warpftp/ftp/ftp_server.dart';
import 'package:warpftp/ftp/limiter.dart';

void main() {
  late Directory root, work;
  late FtpServer server;
  late FtpClient client;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('warp_root');
    work = await Directory.systemTemp.createTemp('warp_work');
    server = FtpServer(root: root.path, user: 'warp', password: 'a1b2c3d4', lanIp: '127.0.0.1');
    final port = await server.start(0);
    client = FtpClient('127.0.0.1', port, 'warp', 'a1b2c3d4');
    await client.connect();
  });

  tearDown(() async {
    client.close();
    await server.stop();
    await root.delete(recursive: true);
    await work.delete(recursive: true);
  });

  Future<File> makeFile(String name, int size) async {
    final f = File('${work.path}/$name');
    final r = Random(42);
    final raf = await f.open(mode: FileMode.write);
    var left = size;
    while (left > 0) {
      final n = min(left, 1 << 20);
      await raf.writeFrom(Uint8List.fromList(List.generate(n, (_) => r.nextInt(256))));
      left -= n;
    }
    await raf.close();
    return f;
  }

  test('wrong password rejected', () async {
    final bad = FtpClient('127.0.0.1', server.port, 'warp', 'nope');
    expect(() => bad.connect(), throwsA(isA<FtpException>()));
  });

  test('upload, list, download round trip with hash equality', () async {
    final f = await makeFile('a.bin', 5 * 1024 * 1024 + 123);
    await client.upload(f, '/a.bin');
    expect(await client.size('/a.bin'), f.lengthSync());
    final l = await client.list('/');
    expect(l.map((e) => e.name), contains('a.bin'));
    final out = File('${work.path}/out.bin');
    await client.download('/a.bin', out);
    expect(await out.readAsBytes(), await f.readAsBytes());
  });

  test('zero-byte file', () async {
    final f = File('${work.path}/z')..writeAsBytesSync([]);
    await client.upload(f, '/z');
    expect(await client.size('/z'), 0);
    final out = File('${work.path}/zo');
    await client.download('/z', out);
    expect(out.lengthSync(), 0);
  });

  test('resume upload and download', () async {
    final f = await makeFile('r.bin', 3 * 1024 * 1024);
    final bytes = await f.readAsBytes();
    // partial remote
    await File('${root.path}/r.bin').writeAsBytes(bytes.sublist(0, 1000000));
    await client.upload(f, '/r.bin', offset: 1000000);
    expect(await File('${root.path}/r.bin').readAsBytes(), bytes);
    // partial local
    final out = File('${work.path}/partial.bin')..writeAsBytesSync(bytes.sublist(0, 777777));
    var got = 0;
    await client.download('/r.bin', out, offset: 777777, onBytes: (n) => got += n);
    expect(got, bytes.length - 777777);
    expect(await out.readAsBytes(), bytes);
  });

  test('mkdirs, rename, delete, recursive delete, hidden files', () async {
    await client.mkdirs('/x/y/z');
    final f = await makeFile('s.txt', 10);
    await client.upload(f, '/x/y/z/s.txt');
    await client.upload(f, '/.warpftp-bundle-1.zip');
    expect((await client.list('/')).map((e) => e.name), isNot(contains('.warpftp-bundle-1.zip')));
    expect(await client.size('/.warpftp-bundle-1.zip'), 10); // still reachable directly
    await client.rename('/x/y/z/s.txt', '/x/y/z/t.txt');
    expect((await client.list('/x/y/z')).single.name, 't.txt');
    await client.deleteRecursive('/x', true);
    expect(await Directory('${root.path}/x').exists(), false);
    await client.deleteFile('/.warpftp-bundle-1.zip');
  });

  test('path jail: .. cannot escape root', () async {
    final secret = File('${root.parent.path}/warp_secret.txt')..writeAsStringSync('secret');
    addTearDown(() => secret.deleteSync());
    expect(await client.size('/../warp_secret.txt'), isNull);
    expect(await client.size('../../warp_secret.txt'), isNull);
  });

  test('MLSD entries carry type/size/modify', () async {
    final f = await makeFile('m.bin', 1234);
    await client.upload(f, '/m.bin');
    await client.mkdirs('/d');
    final l = await client.list('/');
    final m = l.firstWhere((e) => e.name == 'm.bin');
    expect(m.size, 1234);
    expect(m.isDir, false);
    expect(m.modified, isNotNull);
    expect(l.firstWhere((e) => e.name == 'd').isDir, true);
  });

  test('cancel mid-download throws CancelledException and keeps partial data', () async {
    final f = await makeFile('c.bin', 8 * 1024 * 1024);
    await client.upload(f, '/c.bin');
    final c2 = FtpClient('127.0.0.1', server.port, 'warp', 'a1b2c3d4');
    await c2.connect();
    final cancel = CancelToken();
    final out = File('${work.path}/c.out');
    var got = 0;
    final fut = c2.download('/c.bin', out, cancel: cancel, limiter: RateLimiter(2 * 1024 * 1024), onBytes: (n) {
      got += n;
      if (got > 1024 * 1024) cancel.cancel();
    });
    await expectLater(fut, throwsA(isA<CancelledException>()));
    expect(out.lengthSync(), greaterThan(0));
    // resume from what we have with a fresh connection
    final c3 = FtpClient('127.0.0.1', server.port, 'warp', 'a1b2c3d4');
    await c3.connect();
    await c3.download('/c.bin', out, offset: out.lengthSync());
    expect(await out.readAsBytes(), await f.readAsBytes());
    c3.close();
  });

  test('throughput on loopback', () async {
    final f = await makeFile('big.bin', 200 * 1024 * 1024);
    final sw = Stopwatch()..start();
    await client.upload(f, '/big.bin');
    final up = 200 / (sw.elapsedMilliseconds / 1000);
    sw.reset();
    final out = File('${work.path}/big.out');
    await client.download('/big.bin', out);
    final down = 200 / (sw.elapsedMilliseconds / 1000);
    // ignore: avoid_print
    print('loopback upload ${up.toStringAsFixed(0)} MB/s, download ${down.toStringAsFixed(0)} MB/s');
    expect(out.lengthSync(), f.lengthSync());
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('list parsers', () {
    expect(parseListLine('-rw-r--r-- 1 warp warp 1234 Jan  5 12:00 a b.txt')?.name, 'a b.txt');
    expect(parseListLine('drwxr-xr-x 2 u g 0 Jan  5  2020 dir')?.isDir, true);
    expect(parseListLine('01-02-24  10:15AM       <DIR>          Folder')?.isDir, true);
    expect(parseListLine('01-02-2024 10:15PM 1234 file.bin')?.size, 1234);
    expect(parseMlsdLine('type=dir;modify=20240102030405; My Docs')?.name, 'My Docs');
    expect(parseMlsdLine('type=cdir; .'), isNull);
  });
}
