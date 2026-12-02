import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;

import '../app_state.dart';
import '../core/format.dart';
import '../ftp/entry.dart';
import '../services/app_log.dart';
import '../services/platform_services.dart';
import '../transfers/zip.dart';
import 'widgets.dart';

/// Top-level so it can run in a background isolate (keeps 10 000-entry folders smooth).
List<List<Object?>> listLocalDir(String path) {
  final out = <List<Object?>>[];
  for (final e in Directory(path).listSync(followLinks: false)) {
    final name = p.basename(e.path);
    if (isHiddenName(name)) continue;
    try {
      final st = e.statSync();
      final isDir = st.type == FileSystemEntityType.directory;
      out.add([name, isDir, isDir ? 0 : st.size, st.modified.millisecondsSinceEpoch, st.changed.millisecondsSinceEpoch]);
    } catch (_) {}
  }
  return out;
}

/// Top-level on purpose: a closure created inside a State method can drag the whole widget tree
/// (and its ports) into the isolate message.
Future<List<List<Object?>>> listLocalDirAsync(String path) => Isolate.run(() => listLocalDir(path));

class FilesPage extends StatefulWidget {
  final AppState app;
  const FilesPage({super.key, required this.app});
  @override
  State<FilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<FilesPage> {
  final ValueNotifier<String> localDir = ValueNotifier('');
  final ValueNotifier<String> remoteDir = ValueNotifier('/');
  int _tab = 0;
  final _pc = PageController();

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    return LayoutBuilder(builder: (context, box) {
      final local = FilePane(key: const ValueKey('local'), app: app, remote: false, localDir: localDir, remoteDir: remoteDir);
      final peer = FilePane(key: const ValueKey('remote'), app: app, remote: true, localDir: localDir, remoteDir: remoteDir);
      if (box.maxWidth >= 760) {
        return SafeArea(bottom: false, child: Row(children: [Expanded(child: local), const VerticalDivider(width: 1), Expanded(child: peer)]));
      }
      final cs = Theme.of(context).colorScheme;
      return SafeArea(
        bottom: false,
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
            child: SegmentedButton<int>(
              showSelectedIcon: false,
              segments: [
                const ButtonSegment(value: 0, label: Text('This device'), icon: Icon(Icons.smartphone_rounded)),
                ButtonSegment(
                    value: 1,
                    label: Text(app.peerName.isEmpty ? 'Peer' : app.peerName, overflow: TextOverflow.ellipsis),
                    icon: PulseDot(active: app.isPaired, size: 7)),
              ],
              selected: {_tab},
              style: SegmentedButton.styleFrom(selectedBackgroundColor: cs.primaryContainer),
              onSelectionChanged: (v) {
                setState(() => _tab = v.first);
                _pc.animateToPage(v.first, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
              },
            ),
          ),
          Expanded(
            child: PageView(
              controller: _pc,
              onPageChanged: (i) => setState(() => _tab = i),
              children: [_KeepAlive(child: local), _KeepAlive(child: peer)],
            ),
          ),
        ]),
      );
    });
  }
}

class _KeepAlive extends StatefulWidget {
  final Widget child;
  const _KeepAlive({required this.child});
  @override
  State<_KeepAlive> createState() => _KeepAliveState();
}

class _KeepAliveState extends State<_KeepAlive> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

// ----------------------------------------------------------------------------------------

(IconData, Color) iconFor(String name, bool isDir, {bool pinned = false}) {
  if (isDir) return (pinned ? Icons.folder_special_rounded : Icons.folder_rounded, pinned ? const Color(0xFF9B59B6) : const Color(0xFFF5B301));
  final e = p.extension(name).replaceFirst('.', '').toLowerCase();
  const video = {'mp4', 'mkv', 'avi', 'mov', 'wmv', 'webm', 'm4v', 'flv'};
  const audio = {'mp3', 'wav', 'flac', 'aac', 'm4a', 'ogg', 'opus', 'wma'};
  const image = {'jpg', 'jpeg', 'png', 'gif', 'bmp', 'webp', 'heic', 'svg', 'tiff'};
  const archive = {'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz'};
  const code = {'dart', 'js', 'ts', 'py', 'java', 'kt', 'cs', 'cpp', 'c', 'h', 'go', 'rs', 'html', 'css', 'json', 'xml', 'yaml', 'yml', 'sh', 'swift', 'php'};
  const office = {'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods', 'txt', 'md', 'rtf', 'csv'};
  const bin = {'exe', 'msi', 'dll', 'apk', 'ipa', 'bin', 'iso', 'dmg', 'deb'};
  if (video.contains(e)) return (Icons.movie_rounded, const Color(0xFFE53935));
  if (audio.contains(e)) return (Icons.music_note_rounded, const Color(0xFF8E44AD));
  if (image.contains(e)) return (Icons.image_rounded, const Color(0xFF3B82F6));
  if (archive.contains(e)) return (Icons.folder_zip_rounded, const Color(0xFFFFA000));
  if (e == 'pdf') return (Icons.picture_as_pdf_rounded, const Color(0xFFD32F2F));
  if (code.contains(e)) return (Icons.code_rounded, const Color(0xFF2E9E5B));
  if (office.contains(e)) return (Icons.description_rounded, const Color(0xFF2B6CB0));
  if (bin.contains(e)) return (Icons.settings_applications_rounded, const Color(0xFF8D6E63));
  return (Icons.insert_drive_file_rounded, const Color(0xFF90A4AE));
}

String _date(DateTime? d) {
  if (d == null) return '';
  final l = d.toLocal();
  String t(int n) => n.toString().padLeft(2, '0');
  return '${l.year}-${t(l.month)}-${t(l.day)} ${t(l.hour)}:${t(l.minute)}';
}

class FilePane extends StatefulWidget {
  final AppState app;
  final bool remote;
  final ValueNotifier<String> localDir, remoteDir;
  const FilePane({super.key, required this.app, required this.remote, required this.localDir, required this.remoteDir});
  @override
  State<FilePane> createState() => _FilePaneState();
}

class _FilePaneState extends State<FilePane> {
  AppState get app => widget.app;
  bool get remote => widget.remote;
  String get side => remote ? 'remote' : 'local';

  String _path = '';
  List<FtpEntry> _all = [];
  bool _loading = true;
  String? _error;
  String _filter = '';
  bool _searching = false;
  bool _selectMode = false;
  final Set<String> _sel = {};
  bool _editingPath = false;
  late final TextEditingController _pathCtl = TextEditingController();
  late String _sortField;
  late bool _asc;
  StreamSubscription? _sub;
  int _gen = 0;

  @override
  void initState() {
    super.initState();
    final so = app.settings.sortFor(side);
    _sortField = so.field;
    _asc = so.asc;
    _path = remote ? _normRemote(app.settings.lastRemoteDir) : (app.settings.lastLocalDir.isNotEmpty && Directory(app.settings.lastLocalDir).existsSync() ? app.settings.lastLocalDir : app.sharedFolder);
    (remote ? widget.remoteDir : widget.localDir).value = _path;
    _sub = app.folderChanged.listen((e) {
      if (e.remote != remote) return;
      final target = remote ? _normRemote(e.path) : _normLocal(e.path);
      if (target == _path) _load(silent: true);
    });
    app.addListener(_onApp);
    _wasPaired = app.isPaired;
    _load();
  }

  bool _wasPaired = false;
  void _onApp() {
    if (remote && app.isPaired && !_wasPaired) _load();
    _wasPaired = app.isPaired;
    if (!mounted) return;
    setState(() {});
  }

  @override
  void dispose() {
    _sub?.cancel();
    app.removeListener(_onApp);
    _pathCtl.dispose();
    super.dispose();
  }

  static String _normRemote(String s) {
    final t = s.trim().replaceAll('\\', '/');
    final parts = t.split('/').where((e) => e.isNotEmpty && e != '.').toList();
    return '/${parts.join('/')}';
  }

  String _normLocal(String s) {
    final root = app.sharedFolder;
    if (s.startsWith(root)) return p.normalize(s);
    return p.normalize(p.join(root, s.replaceAll(RegExp(r'^/+'), '')));
  }

  Future<void> _load({bool silent = false}) async {
    final gen = ++_gen;
    if (!silent) setState(() { _loading = true; _error = null; });
    try {
      List<FtpEntry> list;
      if (remote) {
        if (!app.isPaired) {
          if (mounted) setState(() { _all = []; _loading = false; });
          return;
        }
        try {
          list = await app.listRemote(_path);
        } catch (e) {
          if (_path != '/') {
            // remembered folder is gone: fall back to the root
            _path = '/';
            list = await app.listRemote('/');
          } else {
            rethrow;
          }
        }
      } else {
        final raw = await listLocalDirAsync(_path);
        list = [
          for (final r in raw) FtpEntry(r[0] as String, r[1] as bool, r[2] as int, DateTime.fromMillisecondsSinceEpoch(r[3] as int), DateTime.fromMillisecondsSinceEpoch(r[4] as int))
        ];
      }
      if (gen != _gen || !mounted) return;
      setState(() {
        _all = list;
        _loading = false;
        _error = null;
        _sel.removeWhere((n) => !list.any((e) => e.name == n));
      });
      if (remote) {
        app.settings.lastRemoteDir = _path;
        widget.remoteDir.value = _path;
      } else {
        app.settings.lastLocalDir = _path;
        widget.localDir.value = _path;
      }
    } catch (e, st) {
      appLog.error(remote ? 'files-remote' : 'files-local', e, st, 'Listing $_path failed');
      if (gen != _gen || !mounted) return;
      setState(() {
        _loading = false;
        _error = e is FileSystemException ? 'Can\'t open this folder (${e.osError?.message ?? e.message}).' : e.toString();
      });
    }
  }

  void _go(String path) {
    setState(() {
      _path = path;
      _sel.clear();
      _selectMode = false;
      _filter = '';
      _searching = false;
    });
    _load();
  }

  bool get _atRoot => remote ? _path == '/' : p.dirname(_path) == _path;
  void _up() => _go(remote ? _normRemote(p.posix.dirname(_path)) : p.dirname(_path));

  String _join(String name) => remote ? (_path == '/' ? '/$name' : '$_path/$name') : p.join(_path, name);

  List<FtpEntry> get _view {
    var l = _all;
    if (_filter.isNotEmpty) l = l.where((e) => e.name.toLowerCase().contains(_filter.toLowerCase())).toList();
    int cmp(FtpEntry a, FtpEntry b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      int c;
      switch (_sortField) {
        case 'size':
          c = a.size.compareTo(b.size);
        case 'modified':
          c = (a.modified ?? DateTime(0)).compareTo(b.modified ?? DateTime(0));
        case 'created':
          c = (a.created ?? DateTime(0)).compareTo(b.created ?? DateTime(0));
        default:
          c = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      }
      return _asc ? c : -c;
    }

    final out = List.of(l)..sort((a, b) {
      if (a.isDir != b.isDir) return a.isDir ? -1 : 1;
      return cmp(a, b);
    });
    return out;
  }

  // ---- actions ----------------------------------------------------------------------------

  void _toast(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), behavior: SnackBarBehavior.floating));

  List<FtpEntry> _selected([FtpEntry? one]) => one != null && !_sel.contains(one.name) ? [one] : _all.where((e) => _sel.contains(e.name)).toList();

  void _send(List<FtpEntry> items) {
    if (!app.isPaired) return _toast('Pair with a device first.');
    final dest = widget.remoteDir.value;
    final bundle = [for (final e in items) BundleItem(_join(e.name), e.isDir, e.name)];
    app.runner.uploadMany(bundle, dest);
    PlatformServices.instance.hapticLight();
    _toast('Sending ${items.length == 1 ? items.first.name : '${items.length} items'}');
    setState(() {
      _sel.clear();
      _selectMode = false;
    });
  }

  void _download(List<FtpEntry> items) {
    final dest = widget.localDir.value.isEmpty ? app.sharedFolder : widget.localDir.value;
    app.runner.downloadMany([for (final e in items) (remotePath: _join(e.name), isDir: e.isDir, name: e.name, size: e.size)], dest);
    PlatformServices.instance.hapticLight();
    _toast('Downloading ${items.length == 1 ? items.first.name : '${items.length} items'}');
    setState(() {
      _sel.clear();
      _selectMode = false;
    });
  }

  Future<void> _rename(FtpEntry e) async {
    final c = TextEditingController(text: e.name);
    String? err;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Rename'),
          content: TextField(controller: c, autofocus: true, decoration: InputDecoration(errorText: err), onChanged: (_) => set(() => err = null)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
                onPressed: () {
                  final v = validateName(c.text);
                  if (v != null) {
                    set(() => err = v);
                  } else {
                    Navigator.pop(ctx, c.text.trim());
                  }
                },
                child: const Text('Rename')),
          ],
        ),
      ),
    );
    if (name == null || name == e.name) return;
    try {
      if (remote) {
        await app.remote((cl) => cl.rename(_join(e.name), _join(name)));
      } else {
        final from = _join(e.name), to = _join(name);
        e.isDir ? await Directory(from).rename(to) : await File(from).rename(to);
      }
      await _load(silent: true);
    } catch (ex, st) {
      appLog.error('files', ex, st, 'Rename failed');
      _toast('Rename failed: $ex');
    }
  }

  Future<void> _newFolder() async {
    final c = TextEditingController(text: 'New folder');
    c.selection = TextSelection(baseOffset: 0, extentOffset: c.text.length);
    String? err;
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          icon: const Icon(Icons.create_new_folder_rounded, color: Color(0xFFF5B301), size: 32),
          title: Text(remote ? 'New folder on ${app.peerName.isEmpty ? 'the other device' : app.peerName}' : 'New folder'),
          content: TextField(
            controller: c,
            autofocus: true,
            decoration: InputDecoration(labelText: 'Folder name', errorText: err),
            onChanged: (_) => set(() => err = null),
            onSubmitted: (_) {
              final v = validateName(c.text);
              if (v != null) {
                set(() => err = v);
              } else {
                Navigator.pop(ctx, c.text.trim());
              }
            },
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
                onPressed: () {
                  final v = validateName(c.text);
                  if (v != null) {
                    set(() => err = v);
                  } else {
                    Navigator.pop(ctx, c.text.trim());
                  }
                },
                child: const Text('Create')),
          ],
        ),
      ),
    );
    if (name == null) return;
    try {
      if (_all.any((e) => e.name == name)) {
        _toast('"$name" already exists here.');
        return;
      }
      if (remote) {
        await app.remote((cl) => cl.mkdirs(_join(name)));
      } else {
        await Directory(_join(name)).create();
      }
      await _load(silent: true);
      _toast('Created "$name"');
    } catch (ex, st) {
      appLog.error(remote ? 'files-remote' : 'files-local', ex, st, 'Create folder "$name" in $_path failed');
      _toast('Couldn\'t create the folder: $ex');
    }
  }

  Future<void> _delete(List<FtpEntry> items) async {
    final what = items.length == 1 ? '"${items.first.name}"' : '${items.length} items';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(Icons.warning_amber_rounded, color: Theme.of(ctx).colorScheme.error, size: 36),
        title: Text('Delete $what?'),
        content: Text(remote
            ? 'This permanently deletes $what from ${app.peerName.isEmpty ? 'the other device' : app.peerName}. This can\'t be undone.'
            : 'This permanently deletes $what from this device. This can\'t be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      for (final e in items) {
        if (remote) {
          await app.remote((cl) => cl.deleteRecursive(_join(e.name), e.isDir));
        } else {
          e.isDir ? await Directory(_join(e.name)).delete(recursive: true) : await File(_join(e.name)).delete();
        }
      }
      setState(() => _sel.clear());
      await _load(silent: true);
    } catch (ex, st) {
      appLog.error('files', ex, st, 'Delete failed');
      _toast('Delete failed: $ex');
    }
  }

  Future<void> _properties(FtpEntry e) async {
    int? count;
    if (e.isDir && !remote) {
      try {
        count = Directory(_join(e.name)).listSync().length;
      } catch (_) {}
    }
    if (!mounted) return;
    final (icon, color) = iconFor(e.name, e.isDir);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: Icon(icon, color: color, size: 36),
        title: Text(e.name, maxLines: 2, overflow: TextOverflow.ellipsis),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            _prop('Location', _path),
            _prop('Type', e.isDir ? 'Folder' : (p.extension(e.name).isEmpty ? 'File' : '${p.extension(e.name).substring(1).toUpperCase()} file')),
            if (!e.isDir) _prop('Size', '${formatSize(e.size)} (${e.size} bytes)'),
            if (count != null) _prop('Contains', '$count items'),
            if (e.created != null) _prop('Created', _date(e.created)),
            if (e.modified != null) _prop('Modified', _date(e.modified)),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
  }

  Widget _prop(String k, String v) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 82, child: Text(k, style: const TextStyle(fontWeight: FontWeight.w600))),
        Expanded(child: SelectableText(v)),
      ]));

  void _togglePin(FtpEntry e) {
    final full = _join(e.name);
    final l = app.settings.pinned.toList();
    l.contains(full) ? l.remove(full) : l.add(full);
    app.settings.pinned = l;
    setState(() {});
  }

  Future<void> _context(FtpEntry e) async {
    PlatformServices.instance.hapticLight();
    final pinned = !remote && app.settings.pinned.contains(_join(e.name));
    final multi = _sel.length > 1 && _sel.contains(e.name);
    final act = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        Widget t(IconData i, String label, String v, {Color? c}) => ListTile(leading: Icon(i, color: c), title: Text(label, style: TextStyle(color: c)), onTap: () => Navigator.pop(ctx, v));
        return SafeArea(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(title: Text(multi ? '${_sel.length} selected' : e.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700))),
            if (!remote) t(Icons.send_rounded, 'Send to ${app.peerName.isEmpty ? 'peer' : app.peerName}', 'send'),
            if (remote) t(Icons.download_rounded, 'Download', 'download'),
            if (e.isDir && !multi) t(Icons.folder_open_rounded, 'Open', 'open'),
            if (!e.isDir && !remote && !multi) t(Icons.open_in_new_rounded, 'Open with…', 'openfile'),
            if (!multi) t(Icons.drive_file_rename_outline_rounded, 'Rename', 'rename'),
            if (!remote && e.isDir && !multi) t(pinned ? Icons.push_pin_outlined : Icons.push_pin_rounded, pinned ? 'Unpin' : 'Pin folder', 'pin', c: const Color(0xFF9B59B6)),
            t(Icons.delete_outline_rounded, remote ? 'Delete permanently' : 'Delete', 'delete', c: Theme.of(ctx).colorScheme.error),
            if (!multi) t(Icons.info_outline_rounded, 'Properties', 'props'),
            t(Icons.refresh_rounded, 'Refresh', 'refresh'),
          ]),
        );
      },
    );
    if (act == null || !mounted) return;
    final items = multi ? _selected() : [e];
    switch (act) {
      case 'send':
        _send(items);
      case 'download':
        _download(items);
      case 'open':
        _go(_join(e.name));
      case 'openfile':
        final r = await OpenFilex.open(_join(e.name));
        if (r.type != ResultType.done) _toast('No app can open this file.');
      case 'rename':
        await _rename(e);
      case 'pin':
        _togglePin(e);
      case 'delete':
        await _delete(items);
      case 'props':
        await _properties(e);
      case 'refresh':
        await _load();
    }
  }

  Future<void> _pickAndSend() async {
    try {
      final r = await FilePicker.pickFiles();
      if (r.isEmpty) return;
      final items = [for (final f in r) if (f.path != null) BundleItem(f.path!, false, f.name)];
      app.runner.uploadMany(items, widget.remoteDir.value);
      _toast('Sending ${items.length} file${items.length == 1 ? '' : 's'}');
    } catch (e, st) {
      appLog.error('files', e, st, 'File picker failed');
      _toast('Couldn\'t pick files: $e');
    }
  }

  // ---- build ------------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    if (remote && !app.isPaired) {
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.link_off_rounded, size: 56, color: cs.outline),
                const SizedBox(height: 12),
                const Text('Not paired', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18)),
                const SizedBox(height: 4),
                Text('Pair with another device on the Share tab to browse its files.', textAlign: TextAlign.center, style: TextStyle(color: cs.onSurfaceVariant)),
              ])));
    }
    final list = _view;
    return Column(children: [
      _header(cs),
      if (!remote) _quickAccess(cs),
      Expanded(
        child: _loading
            ? _skeleton(cs)
            : _error != null
                ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.error_outline_rounded, color: cs.error, size: 48), const SizedBox(height: 8), Text(_error!, textAlign: TextAlign.center), const SizedBox(height: 8), FilledButton.tonal(onPressed: _load, child: const Text('Try again'))])))
                : RefreshIndicator(
                    onRefresh: () => _load(silent: true),
                    child: list.isEmpty
                        ? ListView(children: [SizedBox(height: 220, child: Center(child: Text(_filter.isEmpty ? 'This folder is empty' : 'Nothing matches "$_filter"', style: TextStyle(color: cs.onSurfaceVariant))))])
                        : ListView.builder(
                            itemCount: list.length,
                            itemExtent: 62,
                            itemBuilder: (c, i) => _row(list[i], cs),
                          ),
                  ),
      ),
      if (_sel.isNotEmpty) _actionBar(cs),
    ]);
  }

  Widget _header(ColorScheme cs) {
    final crumbs = remote ? _path : _path;
    return Material(
      color: cs.surfaceContainer.withValues(alpha: 0.5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 2),
        child: Column(children: [
          Row(children: [
            IconButton(onPressed: _atRoot ? null : _up, icon: const Icon(Icons.arrow_upward_rounded), tooltip: 'Up'),
            Expanded(
              child: _editingPath
                  ? TextField(
                      controller: _pathCtl,
                      autofocus: true,
                      style: const TextStyle(fontSize: 14),
                      decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                      onSubmitted: (v) async {
                        setState(() => _editingPath = false);
                        final t = remote ? _normRemote(v) : p.normalize(v.trim());
                        if (!remote && !Directory(t).existsSync()) return _toast('That folder doesn\'t exist.');
                        _go(t);
                      })
                  : InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () => setState(() {
                        _editingPath = true;
                        _pathCtl.text = _path;
                      }),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
                        child: Row(children: [
                          if (remote) ...[PulseDot(active: app.isPaired, size: 6), const SizedBox(width: 2)],
                          Expanded(child: Text(crumbs, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600))),
                        ]),
                      ),
                    ),
            ),
            IconButton(onPressed: _newFolder, icon: const Icon(Icons.create_new_folder_outlined), tooltip: 'New folder'),
            IconButton(onPressed: () => setState(() { _searching = !_searching; if (!_searching) _filter = ''; }), icon: Icon(_searching ? Icons.search_off_rounded : Icons.search_rounded), tooltip: 'Search'),
            IconButton(
                onPressed: () => setState(() {
                      _selectMode = !_selectMode;
                      if (!_selectMode) _sel.clear();
                    }),
                icon: Icon(_selectMode ? Icons.check_box_rounded : Icons.checklist_rounded),
                tooltip: 'Select'),
            PopupMenuButton<String>(
              tooltip: 'Sort & more',
              icon: const Icon(Icons.more_vert_rounded),
              onSelected: (v) {
                if (v == 'refresh') {
                  _load();
                  return;
                }
                if (v == 'newfolder') {
                  _newFolder();
                  return;
                }
                if (v == 'pick') {
                  _pickAndSend();
                  return;
                }
                if (v == 'all') {
                  setState(() => _sel..clear()..addAll(_view.map((e) => e.name)));
                  return;
                }
                if (v == 'none') {
                  setState(_sel.clear);
                  return;
                }
                setState(() {
                  if (_sortField == v) {
                    _asc = !_asc;
                  } else {
                    _sortField = v;
                    _asc = true;
                  }
                });
                app.settings.setSort(side, _sortField, _asc);
              },
              itemBuilder: (_) => [
                for (final (k, l) in [('name', 'Name'), ('size', 'Size'), ('modified', 'Modified'), ('created', 'Created')])
                  PopupMenuItem(value: k, child: Row(children: [Expanded(child: Text(l)), if (_sortField == k) Icon(_asc ? Icons.arrow_upward_rounded : Icons.arrow_downward_rounded, size: 16)])),
                const PopupMenuDivider(),
                const PopupMenuItem(value: 'newfolder', child: Text('New folder…')),
                const PopupMenuItem(value: 'all', child: Text('Select all')),
                const PopupMenuItem(value: 'none', child: Text('Select none')),
                const PopupMenuItem(value: 'refresh', child: Text('Refresh')),
                if (!remote) const PopupMenuItem(value: 'pick', child: Text('Pick files to send…')),
              ],
            ),
          ]),
          if (_searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
              child: TextField(autofocus: true, onChanged: (v) => setState(() => _filter = v), decoration: const InputDecoration(isDense: true, prefixIcon: Icon(Icons.search_rounded), hintText: 'Filter this folder', border: OutlineInputBorder())),
            ),
        ]),
      ),
    );
  }

  Widget _quickAccess(ColorScheme cs) {
    final home = Platform.environment['USERPROFILE'] ?? Platform.environment['HOME'] ?? '';
    final candidates = <(String, String)>[
      ('Shared', app.sharedFolder),
      if (Platform.isAndroid) ...[
        ('Downloads', '/storage/emulated/0/Download'),
        ('DCIM', '/storage/emulated/0/DCIM'),
        ('Pictures', '/storage/emulated/0/Pictures'),
        ('Movies', '/storage/emulated/0/Movies'),
        ('Music', '/storage/emulated/0/Music'),
        ('Documents', '/storage/emulated/0/Documents'),
      ] else if (home.isNotEmpty && !Platform.isIOS) ...[
        ('Downloads', p.join(home, 'Downloads')),
        ('Documents', p.join(home, 'Documents')),
        ('Pictures', p.join(home, 'Pictures')),
        ('Music', p.join(home, 'Music')),
        ('Videos', p.join(home, Platform.isWindows ? 'Videos' : 'Movies')),
      ],
    ];
    final chips = <Widget>[];
    for (final (label, path) in candidates) {
      if (!Directory(path).existsSync()) continue;
      chips.add(Padding(padding: const EdgeInsets.only(right: 6), child: ActionChip(visualDensity: VisualDensity.compact, label: Text(label), onPressed: () => _go(path))));
    }
    for (final pin in app.settings.pinned) {
      if (!Directory(pin).existsSync()) continue;
      chips.add(Padding(
          padding: const EdgeInsets.only(right: 6),
          child: ActionChip(
              visualDensity: VisualDensity.compact,
              avatar: const Icon(Icons.push_pin_rounded, size: 14, color: Color(0xFF9B59B6)),
              side: const BorderSide(color: Color(0xFF9B59B6)),
              label: Text(p.basename(pin)),
              onPressed: () => _go(pin))));
    }
    if (chips.isEmpty) return const SizedBox();
    return SizedBox(height: 44, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6), children: chips));
  }

  Widget _row(FtpEntry e, ColorScheme cs) {
    final pinned = !remote && e.isDir && app.settings.pinned.contains(_join(e.name));
    final (icon, color) = iconFor(e.name, e.isDir, pinned: pinned);
    final selected = _sel.contains(e.name);
    final sub = [if (!e.isDir) formatSize(e.size), _date(e.modified)].where((s) => s.isNotEmpty).join('  ·  ');
    return InkWell(
      onTap: () {
        if (_selectMode || _sel.isNotEmpty) {
          setState(() => selected ? _sel.remove(e.name) : _sel.add(e.name));
        } else if (e.isDir) {
          _go(_join(e.name));
        } else if (!remote) {
          OpenFilex.open(_join(e.name));
        } else {
          _context(e);
        }
      },
      onLongPress: () => _context(e),
      child: Container(
        color: selected ? cs.primaryContainer.withValues(alpha: 0.45) : null,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(children: [
          if (_selectMode || _sel.isNotEmpty)
            Padding(padding: const EdgeInsets.only(right: 8), child: Icon(selected ? Icons.check_circle_rounded : Icons.circle_outlined, color: selected ? cs.primary : cs.outline)),
          Icon(icon, color: color, size: 32),
          const SizedBox(width: 12),
          Expanded(
              child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w500)),
            if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
          ])),
          if (e.isDir) Icon(Icons.chevron_right_rounded, color: cs.outline),
        ]),
      ),
    );
  }

  Widget _actionBar(ColorScheme cs) {
    final sel = _selected();
    return Material(
      elevation: 8,
      color: cs.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(children: [
            Text('${_sel.length} selected', style: const TextStyle(fontWeight: FontWeight.w600)),
            const Spacer(),
            TextButton(onPressed: () => setState(_sel.clear), child: const Text('None')),
            const SizedBox(width: 4),
            if (remote)
              FilledButton.icon(onPressed: () => _download(sel), icon: const Icon(Icons.download_rounded), label: const Text('Download'))
            else
              FilledButton.icon(onPressed: app.isPaired ? () => _send(sel) : null, icon: const Icon(Icons.send_rounded), label: Text('Send to ${app.peerName.isEmpty ? 'peer' : app.peerName}')),
          ]),
        ),
      ),
    );
  }

  Widget _skeleton(ColorScheme cs) => ListView.builder(
        itemCount: 9,
        itemExtent: 62,
        itemBuilder: (_, i) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(children: [
            _shimmer(32, 32, cs, radius: 8),
            const SizedBox(width: 12),
            Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [_shimmer(140 + (i % 3) * 40, 12, cs), const SizedBox(height: 6), _shimmer(90, 9, cs)])),
          ]),
        ),
      );

  Widget _shimmer(double w, double h, ColorScheme cs, {double radius = 6}) => _Shimmer(width: w, height: h, radius: radius);
}

class _Shimmer extends StatefulWidget {
  final double width, height, radius;
  const _Shimmer({required this.width, required this.height, required this.radius});
  @override
  State<_Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<_Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1200))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context).colorScheme.onSurface;
    return AnimatedBuilder(
        animation: _c,
        builder: (_, __) => Container(
            width: widget.width, height: widget.height, decoration: BoxDecoration(color: base.withValues(alpha: 0.06 + 0.08 * _c.value), borderRadius: BorderRadius.circular(widget.radius))));
  }
}
