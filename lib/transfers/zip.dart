import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

/// One bundle item: local path, whether it is a directory, and the name used at the zip root.
class BundleItem {
  final String path;
  final bool isDir;
  final String name;
  const BundleItem(this.path, this.isDir, this.name);
}

String bundleZipName(String id) => '.warpftp-bundle-$id.zip';

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1);
    }
    t[n] = c;
  }
  return t;
}();

int crc32Update(int crc, Uint8List data, int len) {
  var c = crc ^ 0xFFFFFFFF;
  final t = _crcTable;
  for (var i = 0; i < len; i++) {
    c = t[(c ^ data[i]) & 0xFF] ^ (c >> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}

const _incompressible = {
  'zip', 'rar', '7z', 'gz', 'bz2', 'xz', 'jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif', 'mp4', 'mkv', 'mov',
  'avi', 'webm', 'm4v', 'mp3', 'm4a', 'aac', 'ogg', 'opus', 'flac', 'apk', 'ipa', 'docx', 'xlsx', 'pptx', 'pdf'
};

/// Streaming ZIP writer (data descriptors + zip64 as needed). Never holds a file in memory.
/// Media-like files are STOREd, others use fastest deflate. Readable by .NET ZipFile / any unzip.
class ZipWriter {
  final RandomAccessFile _out;
  int _offset = 0;
  final _central = BytesBuilder(copy: false);
  int _count = 0;
  ZipWriter._(this._out);

  static Future<ZipWriter> create(String path) async =>
      ZipWriter._(await File(path).open(mode: FileMode.write));

  Future<void> _w(List<int> b) async {
    await _out.writeFrom(b);
    _offset += b.length;
  }

  static (int, int) _dosTime(DateTime t) {
    final time = (t.hour << 11) | (t.minute << 5) | (t.second ~/ 2);
    final date = (((t.year - 1980).clamp(0, 127)) << 9) | (t.month << 5) | t.day;
    return (time, date);
  }

  Future<void> addDirectory(String entryName) async {
    final name = entryName.endsWith('/') ? entryName : '$entryName/';
    final nb = Uint8List.fromList(utf8.encode(name));
    final (dt, dd) = _dosTime(DateTime.now());
    final headerOffset = _offset;
    final h = ByteData(30);
    h.setUint32(0, 0x04034b50, Endian.little);
    h.setUint16(4, 20, Endian.little);
    h.setUint16(6, 0x0800, Endian.little);
    h.setUint16(10, dt, Endian.little);
    h.setUint16(12, dd, Endian.little);
    h.setUint16(26, nb.length, Endian.little);
    await _w(h.buffer.asUint8List());
    await _w(nb);
    _addCentral(nb, 0x0800, 0, dt, dd, 0, 0, 0, headerOffset, 0x10, false);
  }

  Future<void> addFile(String entryName, File file, {void Function(int n)? onBytes}) async {
    final nb = Uint8List.fromList(utf8.encode(entryName));
    final ext = p.extension(entryName).replaceFirst('.', '').toLowerCase();
    final store = _incompressible.contains(ext);
    final st = await file.stat();
    final (dt, dd) = _dosTime(st.modified.toLocal());
    final headerOffset = _offset;
    const flags = 0x0808; // data descriptor + UTF-8 names
    final method = store ? 0 : 8;
    final h = ByteData(30);
    h.setUint32(0, 0x04034b50, Endian.little);
    h.setUint16(4, 45, Endian.little);
    h.setUint16(6, flags, Endian.little);
    h.setUint16(8, method, Endian.little);
    h.setUint16(10, dt, Endian.little);
    h.setUint16(12, dd, Endian.little);
    h.setUint32(18, 0xFFFFFFFF, Endian.little); // sizes in zip64 descriptor
    h.setUint32(22, 0xFFFFFFFF, Endian.little);
    h.setUint16(26, nb.length, Endian.little);
    final extra = ByteData(4)
      ..setUint16(0, 0x0001, Endian.little)
      ..setUint16(2, 0, Endian.little);
    h.setUint16(28, 4, Endian.little);
    await _w(h.buffer.asUint8List());
    await _w(nb);
    await _w(extra.buffer.asUint8List());

    var crc = 0, usize = 0, csize = 0;
    final raf = await file.open();
    try {
      final buf = Uint8List(1 << 20);
      final enc = store ? null : _RawDeflate();
      while (true) {
        final n = await raf.readInto(buf);
        if (n <= 0) break;
        crc = crc32Update(crc, buf, n);
        usize += n;
        onBytes?.call(n);
        if (store) {
          await _w(Uint8List.sublistView(buf, 0, n));
          csize += n;
        } else {
          final out = enc!.add(Uint8List.sublistView(buf, 0, n));
          for (final c in out) {
            await _w(c);
            csize += c.length;
          }
        }
      }
      if (!store) {
        for (final c in _lastOf(enc!)) {
          await _w(c);
          csize += c.length;
        }
      }
    } finally {
      await raf.close();
    }
    // zip64 data descriptor
    final d = ByteData(24);
    d.setUint32(0, 0x08074b50, Endian.little);
    d.setUint32(4, crc, Endian.little);
    d.setUint64(8, csize, Endian.little);
    d.setUint64(16, usize, Endian.little);
    await _w(d.buffer.asUint8List());
    _addCentral(nb, flags, method, dt, dd, crc, csize, usize, headerOffset, 0, true);
  }

  Iterable<Uint8List> _lastOf(_RawDeflate e) => e.finish();

  void _addCentral(Uint8List nb, int flags, int method, int dt, int dd, int crc, int csize, int usize,
      int headerOffset, int extAttr, bool zip64) {
    final extraLen = zip64 ? 28 : 0;
    final c = ByteData(46);
    c.setUint32(0, 0x02014b50, Endian.little);
    c.setUint16(4, 45, Endian.little);
    c.setUint16(6, zip64 ? 45 : 20, Endian.little);
    c.setUint16(8, flags, Endian.little);
    c.setUint16(10, method, Endian.little);
    c.setUint16(12, dt, Endian.little);
    c.setUint16(14, dd, Endian.little);
    c.setUint32(16, crc, Endian.little);
    c.setUint32(20, zip64 ? 0xFFFFFFFF : csize, Endian.little);
    c.setUint32(24, zip64 ? 0xFFFFFFFF : usize, Endian.little);
    c.setUint16(28, nb.length, Endian.little);
    c.setUint16(30, extraLen, Endian.little);
    c.setUint32(38, extAttr, Endian.little);
    c.setUint32(42, zip64 ? 0xFFFFFFFF : headerOffset, Endian.little);
    _central.add(c.buffer.asUint8List());
    _central.add(nb);
    if (zip64) {
      final e = ByteData(28)
        ..setUint16(0, 0x0001, Endian.little)
        ..setUint16(2, 24, Endian.little)
        ..setUint64(4, usize, Endian.little)
        ..setUint64(12, csize, Endian.little)
        ..setUint64(20, headerOffset, Endian.little);
      _central.add(e.buffer.asUint8List());
    }
    _count++;
  }

  Future<void> close() async {
    final cdStart = _offset;
    final cd = _central.takeBytes();
    await _w(cd);
    final cdSize = cd.length;
    // zip64 end of central directory + locator + EOCD
    final z = ByteData(56)
      ..setUint32(0, 0x06064b50, Endian.little)
      ..setUint64(4, 44, Endian.little)
      ..setUint16(12, 45, Endian.little)
      ..setUint16(14, 45, Endian.little)
      ..setUint64(24, _count, Endian.little)
      ..setUint64(32, _count, Endian.little)
      ..setUint64(40, cdSize, Endian.little)
      ..setUint64(48, cdStart, Endian.little);
    final z64Offset = _offset;
    await _w(z.buffer.asUint8List());
    final loc = ByteData(20)
      ..setUint32(0, 0x07064b50, Endian.little)
      ..setUint64(8, z64Offset, Endian.little)
      ..setUint32(16, 1, Endian.little);
    await _w(loc.buffer.asUint8List());
    final e = ByteData(22)
      ..setUint32(0, 0x06054b50, Endian.little)
      ..setUint16(8, _count > 0xFFFF ? 0xFFFF : _count, Endian.little)
      ..setUint16(10, _count > 0xFFFF ? 0xFFFF : _count, Endian.little)
      ..setUint32(12, 0xFFFFFFFF, Endian.little)
      ..setUint32(16, 0xFFFFFFFF, Endian.little);
    await _w(e.buffer.asUint8List());
    await _out.flush();
    await _out.close();
  }

  Future<void> abort() async {
    try {
      await _out.close();
    } catch (_) {}
  }
}

/// Raw deflate (no zlib header) at the fastest level, chunk by chunk.
class _RawDeflate {
  final _chunks = <Uint8List>[];
  late final ByteConversionSink _sink = ZLibEncoder(raw: true, level: 1).startChunkedConversion(_Collect(_chunks));
  List<Uint8List> add(Uint8List data) {
    _sink.add(data);
    final r = List<Uint8List>.from(_chunks);
    _chunks.clear();
    return r;
  }

  List<Uint8List> finish() {
    _sink.close();
    final r = List<Uint8List>.from(_chunks);
    _chunks.clear();
    return r;
  }
}

class _Collect implements Sink<List<int>> {
  final List<Uint8List> out;
  _Collect(this.out);
  @override
  void add(List<int> data) => out.add(Uint8List.fromList(data));
  @override
  void close() {}
}

/// Packs [items] into [zipPath]. Directory contents are walked; paths use forward slashes.
Future<void> createBundle(String zipPath, List<BundleItem> items,
    {void Function(int i, int n)? progress, bool Function()? cancelled}) async {
  final files = <(String file, String entry)>[];
  final dirs = <String>[];
  for (final it in items) {
    if (!it.isDir) {
      files.add((it.path, it.name));
      continue;
    }
    dirs.add('${it.name}/');
    final root = Directory(it.path);
    await for (final e in root.list(recursive: true, followLinks: false)) {
      final rel = p.relative(e.path, from: it.path).replaceAll('\\', '/');
      if (e is Directory) {
        dirs.add('${it.name}/$rel/');
      } else if (e is File) {
        files.add((e.path, '${it.name}/$rel'));
      }
    }
  }
  final zw = await ZipWriter.create(zipPath);
  try {
    for (final d in dirs) {
      await zw.addDirectory(d);
    }
    var i = 0;
    for (final (f, entry) in files) {
      if (cancelled?.call() ?? false) throw const _Cancelled();
      progress?.call(++i, files.length);
      await zw.addFile(entry, File(f));
    }
    await zw.close();
  } catch (_) {
    await zw.abort();
    try {
      await File(zipPath).delete();
    } catch (_) {}
    rethrow;
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}

/// Extracts [zipPath] into [destDir] (overwriting). Rejects entries that escape [destDir] (zip-slip).
Future<void> extractBundle(String zipPath, String destDir) async {
  final root = p.normalize(p.absolute(destDir));
  await Directory(root).create(recursive: true);
  final raf = await File(zipPath).open();
  try {
    final entries = await _readCentral(raf);
    for (final e in entries) {
      final name = e.name.replaceAll('\\', '/');
      final full = p.normalize(p.join(root, name));
      if (full != root && !p.isWithin(root, full)) continue; // zip-slip
      if (name.endsWith('/')) {
        await Directory(full).create(recursive: true);
        continue;
      }
      await Directory(p.dirname(full)).create(recursive: true);
      await _extractEntry(raf, e, File(full));
    }
  } finally {
    await raf.close();
  }
}

class _Entry {
  final String name;
  final int method, csize, usize, offset;
  _Entry(this.name, this.method, this.csize, this.usize, this.offset);
}

Future<List<_Entry>> _readCentral(RandomAccessFile raf) async {
  final len = await raf.length();
  final tailLen = len < 70000 ? len : 70000;
  await raf.setPosition(len - tailLen);
  final tail = await raf.read(tailLen);
  final bd = ByteData.sublistView(Uint8List.fromList(tail));
  var eocd = -1;
  for (var i = tail.length - 22; i >= 0; i--) {
    if (bd.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw const FormatException('Not a zip file');
  var count = bd.getUint16(eocd + 10, Endian.little);
  var cdSize = bd.getUint32(eocd + 12, Endian.little);
  var cdOff = bd.getUint32(eocd + 16, Endian.little);
  if (count == 0xFFFF || cdSize == 0xFFFFFFFF || cdOff == 0xFFFFFFFF) {
    // zip64 locator sits right before EOCD
    final loc = eocd - 20;
    if (loc >= 0 && bd.getUint32(loc, Endian.little) == 0x07064b50) {
      final z64 = bd.getUint64(loc + 8, Endian.little);
      await raf.setPosition(z64);
      final z = ByteData.sublistView(Uint8List.fromList(await raf.read(56)));
      count = z.getUint64(32, Endian.little);
      cdSize = z.getUint64(40, Endian.little);
      cdOff = z.getUint64(48, Endian.little);
    }
  }
  await raf.setPosition(cdOff);
  final cd = ByteData.sublistView(Uint8List.fromList(await raf.read(cdSize)));
  final out = <_Entry>[];
  var pos = 0;
  while (pos + 46 <= cd.lengthInBytes && cd.getUint32(pos, Endian.little) == 0x02014b50) {
    final method = cd.getUint16(pos + 10, Endian.little);
    var csize = cd.getUint32(pos + 20, Endian.little);
    var usize = cd.getUint32(pos + 24, Endian.little);
    final nlen = cd.getUint16(pos + 28, Endian.little);
    final elen = cd.getUint16(pos + 30, Endian.little);
    final clen = cd.getUint16(pos + 32, Endian.little);
    var off = cd.getUint32(pos + 42, Endian.little);
    final nameBytes = cd.buffer.asUint8List(cd.offsetInBytes + pos + 46, nlen);
    final name = _decodeName(nameBytes);
    // zip64 extra field
    var ep = pos + 46 + nlen;
    final eend = ep + elen;
    while (ep + 4 <= eend) {
      final id = cd.getUint16(ep, Endian.little), sz = cd.getUint16(ep + 2, Endian.little);
      if (id == 0x0001) {
        var q = ep + 4;
        if (usize == 0xFFFFFFFF) {
          usize = cd.getUint64(q, Endian.little);
          q += 8;
        }
        if (csize == 0xFFFFFFFF) {
          csize = cd.getUint64(q, Endian.little);
          q += 8;
        }
        if (off == 0xFFFFFFFF) {
          off = cd.getUint64(q, Endian.little);
        }
      }
      ep += 4 + sz;
    }
    out.add(_Entry(name, method, csize, usize, off));
    pos += 46 + nlen + elen + clen;
  }
  return out;
}

String _decodeName(List<int> b) {
  try {
    return utf8.decode(b);
  } catch (_) {
    return String.fromCharCodes(b);
  }
}

Future<void> _extractEntry(RandomAccessFile raf, _Entry e, File out) async {
  await raf.setPosition(e.offset);
  final lh = ByteData.sublistView(Uint8List.fromList(await raf.read(30)));
  if (lh.getUint32(0, Endian.little) != 0x04034b50) throw const FormatException('Bad zip entry');
  final nlen = lh.getUint16(26, Endian.little), elen = lh.getUint16(28, Endian.little);
  final dataStart = e.offset + 30 + nlen + elen;
  final sink = out.openWrite();
  try {
    await raf.setPosition(dataStart);
    var left = e.csize;
    Stream<List<int>> src() async* {
      while (left > 0) {
        final n = left < (1 << 20) ? left : (1 << 20);
        final c = await raf.read(n);
        if (c.isEmpty) throw const FormatException('Truncated zip');
        left -= c.length;
        yield c;
      }
    }

    if (e.method == 0) {
      await sink.addStream(src());
    } else if (e.method == 8) {
      await sink.addStream(src().transform(ZLibDecoder(raw: true)));
    } else {
      throw FormatException('Unsupported zip method ${e.method}');
    }
  } finally {
    await sink.close();
  }
}


/// One entry of a zip archive, for in-app browsing.
class ZipEntryInfo {
  final String name;
  final int size;
  final bool isDir;
  const ZipEntryInfo(this.name, this.size, this.isDir);
}

/// Lists the entries of [zipPath] without extracting anything.
Future<List<ZipEntryInfo>> listZipEntries(String zipPath) async {
  final raf = await File(zipPath).open();
  try {
    return [
      for (final e in await _readCentral(raf))
        ZipEntryInfo(e.name.replaceAll('\\', '/'), e.usize, e.name.endsWith('/')),
    ];
  } finally {
    await raf.close();
  }
}

/// Extracts the single entry [entryName] of [zipPath] into [out].
Future<void> extractZipEntry(String zipPath, String entryName, File out) async {
  final raf = await File(zipPath).open();
  try {
    final entries = await _readCentral(raf);
    final e = entries.firstWhere((x) => x.name.replaceAll('\\', '/') == entryName, orElse: () => throw const FormatException('Entry not found'));
    await out.parent.create(recursive: true);
    await _extractEntry(raf, e, out);
  } finally {
    await raf.close();
  }
}
