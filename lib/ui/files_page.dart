import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show ScaffoldMessenger, SnackBar, SnackBarBehavior;
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;

import '../app_state.dart';
import '../core/format.dart';
import '../ftp/entry.dart';
import '../services/app_log.dart';
import '../services/platform_services.dart';
import '../transfers/zip.dart';
import 'ios.dart';
import 'preview_page.dart';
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
  // Remembered in AppState so the Files tab keeps the user's choice (and opens on the peer after pairing).
  late int _tab = widget.app.filesTab;
  late final _pc = PageController(initialPage: _tab);

  @override
  void dispose() {
    _pc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = widget.app;
    final ios = Ios.of(context);
    return LayoutBuilder(builder: (context, box) {
      final local = FilePane(key: const ValueKey('local'), app: app, remote: false, localDir: localDir, remoteDir: remoteDir);
      final peer = FilePane(key: const ValueKey('remote'), app: app, remote: true, localDir: localDir, remoteDir: remoteDir);
      if (box.maxWidth >= 760) {
        return CupertinoPageScaffold(
          backgroundColor: ios.bg,
          child: SafeArea(bottom: false, child: Row(children: [Expanded(child: local), Container(width: Ios.hairline, color: ios.separator), Expanded(child: peer)])),
        );
      }
      return CupertinoPageScaffold(
        backgroundColor: ios.bg,
        navigationBar: CupertinoNavigationBar(
          automaticallyImplyLeading: false,
          backgroundColor: ios.bar,
          border: Border(bottom: BorderSide(color: ios.separator, width: Ios.hairline)),
          middle: SizedBox(
            width: 280,
            child: CupertinoSlidingSegmentedControl<int>(
              groupValue: _tab,
              children: {
                0: const Text('This device'),
                1: Row(mainAxisSize: MainAxisSize.min, children: [
                  PulseDot(active: app.isPaired, size: 6),
                  const SizedBox(width: 2),
                  Flexible(child: Text(app.peerName.isEmpty ? 'Peer' : app.peerName, overflow: TextOverflow.ellipsis)),
                ]),
              },
              onValueChanged: (v) {
                if (v == null) return;
                setState(() => _tab = v);
                app.filesTab = v;
                _pc.animateToPage(v, duration: const Duration(milliseconds: 300), curve: Curves.easeOutCubic);
              },
            ),
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: PageView(
            controller: _pc,
            onPageChanged: (i) {
              app.filesTab = i;
              setState(() => _tab = i);
            },
            children: [_KeepAlive(child: local), _KeepAlive(child: peer)],
          ),
        ),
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

(IconData, Color) iconFor(String name, bool isDir, Ios ios, {bool pinned = false}) {
  if (isDir) return (pinned ? CupertinoIcons.folder_badge_plus : CupertinoIcons.folder_fill, pinned ? ios.purple : const Color(0xFF4DA3FF));
  final e = p.extension(name).replaceFirst('.', '').toLowerCase();
  const video = {'mp4', 'mkv', 'avi', 'mov', 'wmv', 'webm', 'm4v', 'flv'};
  const audio = {'mp3', 'wav', 'flac', 'aac', 'm4a', 'ogg', 'opus', 'wma'};
  const image = {'jpg', 'jpeg', 'png', 'gif', 'bmp', 'webp', 'heic', 'svg', 'tiff'};
  const archive = {'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz'};
  const code = {'dart', 'js', 'ts', 'py', 'java', 'kt', 'cs', 'cpp', 'c', 'h', 'go', 'rs', 'html', 'css', 'json', 'xml', 'yaml', 'yml', 'sh', 'swift', 'php'};
  const office = {'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'odt', 'ods', 'txt', 'md', 'rtf', 'csv'};
  const bin = {'exe', 'msi', 'dll', 'apk', 'ipa', 'bin', 'iso', 'dmg', 'deb'};
  if (video.contains(e)) return (CupertinoIcons.film_fill, ios.red);
  if (audio.contains(e)) return (CupertinoIcons.music_note_2, ios.purple);
  if (image.contains(e)) return (CupertinoIcons.photo_fill, ios.blue);
  if (archive.contains(e)) return (CupertinoIcons.archivebox_fill, ios.orange);
  if (e == 'pdf') return (CupertinoIcons.doc_richtext, ios.red);
  if (code.contains(e)) return (CupertinoIcons.chevron_left_slash_chevron_right, ios.green);
  if (office.contains(e)) return (CupertinoIcons.doc_text_fill, ios.blue);
  if (bin.contains(e)) return (CupertinoIcons.gear_alt_fill, const Color(0xFFA2845E));
  return (CupertinoIcons.doc_fill, ios.gray);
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
    _path = remote
        ? _normRemote(app.settings.lastRemoteDir)
        : (app.settings.lastLocalDir.isNotEmpty && _inRoot(app.settings.lastLocalDir) && Directory(app.settings.lastLocalDir).existsSync() ? app.settings.lastLocalDir : app.sharedFolder);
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
    if (!_inRoot(_path)) _path = app.sharedFolder; // never list anything outside the shared folder on phones
    final gen = ++_gen;
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      List<FtpEntry> list;
      if (remote) {
        if (!app.isPaired) {
          if (mounted) {
            setState(() {
              _all = [];
              _loading = false;
            });
          }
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

  /// Phones (esp. iOS) sandbox each app: local browsing is locked to the shared folder, never above it.
  bool get _locked => !remote && AppState.isMobile;

  bool _inRoot(String path) {
    if (!_locked) return true;
    final root = p.normalize(p.absolute(app.sharedFolder));
    final x = p.normalize(p.absolute(path));
    return x == root || p.isWithin(root, x);
  }

  void _go(String path) {
    if (!_inRoot(path)) path = app.sharedFolder;
    setState(() {
      _path = path;
      _sel.clear();
      _selectMode = false;
      _filter = '';
      _searching = false;
    });
    _load();
  }

  bool get _atRoot => remote ? _path == '/' : (p.dirname(_path) == _path || !_inRoot(p.dirname(_path)));
  void _up() => _atRoot ? null : _go(remote ? _normRemote(p.posix.dirname(_path)) : p.dirname(_path));

  String _join(String name) => remote ? (_path == '/' ? '/$name' : '$_path/$name') : p.join(_path, name);

  List<FtpEntry> get _view {
    var l = _all;
    if (_filter.isNotEmpty) l = l.where((e) => e.name.toLowerCase().contains(_filter.toLowerCase())).toList();
    int cmp(FtpEntry a, FtpEntry b) {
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

    return List.of(l)
      ..sort((a, b) {
        if (a.isDir != b.isDir) return a.isDir ? -1 : 1; // folders always first
        return cmp(a, b);
      });
  }

  // ---- actions ----------------------------------------------------------------------------

  void _toast(String m) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(m), behavior: SnackBarBehavior.floating));

  List<FtpEntry> _selected() => _all.where((e) => _sel.contains(e.name)).toList();

  void _send(List<FtpEntry> items) {
    if (!app.isPaired) return _toast('Pair with a device first.');
    final dest = widget.remoteDir.value;
    app.runner.uploadMany([for (final e in items) BundleItem(_join(e.name), e.isDir, e.name)], dest);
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
    final name = await iosPrompt(context, 'Rename', e.name, confirm: 'Rename', validate: validateName);
    if (name == null || name == e.name) return;
    try {
      if (remote) {
        await app.remote((cl) => cl.rename(_join(e.name), _join(name)));
      } else {
        final from = _join(e.name), to = _join(name);
        e.isDir ? await Directory(from).rename(to) : await File(from).rename(to);
      }
      await _load(silent: true);
      app.announceDirChanged(remote: remote, path: _path);
    } catch (ex, st) {
      appLog.error('files', ex, st, 'Rename failed');
      if (mounted) await iosAlert(context, 'Rename failed', '$ex');
    }
  }

  Future<void> _newFolder() async {
    final name = await iosPrompt(context, 'New Folder', 'New folder',
        confirm: 'Create', validate: validateName, message: remote ? 'On ${app.peerName.isEmpty ? 'the other device' : app.peerName}' : null);
    if (name == null) return;
    try {
      if (_all.any((e) => e.name == name)) {
        if (mounted) await iosAlert(context, 'Already exists', '"$name" already exists here.');
        return;
      }
      if (remote) {
        await app.remote((cl) => cl.mkdirs(_join(name)));
      } else {
        await Directory(_join(name)).create();
      }
      await _load(silent: true);
      app.announceDirChanged(remote: remote, path: _path);
    } catch (ex, st) {
      appLog.error(remote ? 'files-remote' : 'files-local', ex, st, 'Create folder "$name" in $_path failed');
      if (mounted) await iosAlert(context, 'Couldn\'t create the folder', '$ex');
    }
  }

  Future<void> _delete(List<FtpEntry> items) async {
    final what = items.length == 1 ? '"${items.first.name}"' : '${items.length} items';
    final ok = await iosConfirm(
      context,
      'Delete $what?',
      remote
          ? 'This permanently deletes $what from ${app.peerName.isEmpty ? 'the other device' : app.peerName}. This can\'t be undone.'
          : 'This permanently deletes $what from this device. This can\'t be undone.',
      confirm: 'Delete',
      destructive: true,
    );
    if (!ok) return;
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
      app.announceDirChanged(remote: remote, path: _path);
    } catch (ex, st) {
      appLog.error('files', ex, st, 'Delete failed');
      if (mounted) await iosAlert(context, 'Delete failed', '$ex');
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
    final lines = [
      'Location: $_path',
      'Type: ${e.isDir ? 'Folder' : (p.extension(e.name).isEmpty ? 'File' : '${p.extension(e.name).substring(1).toUpperCase()} file')}',
      if (!e.isDir) 'Size: ${formatSize(e.size)} (${e.size} bytes)',
      if (count != null) 'Contains: $count items',
      if (e.created != null) 'Created: ${_date(e.created)}',
      if (e.modified != null) 'Modified: ${_date(e.modified)}',
    ];
    await iosAlert(context, e.name, lines.join('\n'));
  }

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
    SheetAction a(String label, IconData? icon, String v, {bool destructive = false}) => (label: label, icon: icon, value: v, destructive: destructive);
    final act = await iosSheet(
      context,
      title: multi ? '${_sel.length} selected' : e.name,
      actions: [
        if (!remote) a('Send to ${app.peerName.isEmpty ? 'peer' : app.peerName}', CupertinoIcons.paperplane, 'send'),
        if (remote) a('Download', CupertinoIcons.cloud_download, 'download'),
        if (e.isDir && !multi) a('Open', CupertinoIcons.folder_open, 'open'),
        if (!multi && _canStream(e)) a('Play', CupertinoIcons.play_circle, 'stream'),
        if (!e.isDir && !multi && previewKind(e.name) != null) a(_canStream(e) ? 'Preview (download first)' : 'Preview', CupertinoIcons.eye, 'preview'),
        if (!e.isDir && !remote && !multi) a('Open With…', CupertinoIcons.arrow_up_right_square, 'openfile'),
        if (!multi) a('Rename', CupertinoIcons.pencil, 'rename'),
        if (!remote && e.isDir && !multi) a(pinned ? 'Unpin Folder' : 'Pin Folder', CupertinoIcons.pin, 'pin'),
        if (!multi) a('Get Info', CupertinoIcons.info, 'props'),
        a('Refresh', CupertinoIcons.refresh, 'refresh'),
        a(remote ? 'Delete Permanently' : 'Delete', CupertinoIcons.trash, 'delete', destructive: true),
      ],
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
      case 'stream':
        await _stream(e);
      case 'preview':
        await _preview(e);
      case 'openfile':
        final r = await OpenFilex.open(_join(e.name));
        if (r.type != ResultType.done && mounted) await iosAlert(context, 'Can\'t open', 'No app can open this file.');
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

  /// A video in the other device's listing that can be played straight from it, without downloading first.
  bool _canStream(FtpEntry e) => remote && !e.isDir && app.canStreamFromPeer && streamableVideo(e.name);

  Future<void> _stream(FtpEntry e) => playStream(context, app, name: e.name, ftpPath: _join(e.name), size: e.size);

  Future<void> _preview(FtpEntry e) => openPreview(context, app,
      name: e.name, localPath: remote ? null : _join(e.name), remotePath: remote ? _join(e.name) : null, size: e.size);

  Future<void> _pickAndSend() async {
    try {
      final r = await FilePicker.pickFiles();
      if (r.isEmpty) return;
      final items = [for (final f in r) if (f.path != null) BundleItem(f.path!, false, f.name)];
      app.runner.uploadMany(items, widget.remoteDir.value);
      _toast('Sending ${items.length} file${items.length == 1 ? '' : 's'}');
    } catch (e, st) {
      appLog.error('files', e, st, 'File picker failed');
      if (mounted) await iosAlert(context, 'Couldn\'t pick files', '$e');
    }
  }

  Future<void> _moreMenu() async {
    SheetAction a(String label, IconData? icon, String v) => (label: label, icon: icon, value: v, destructive: false);
    String sortLabel(String k, String l) => _sortField == k ? '$l  ${_asc ? '↑' : '↓'}' : l;
    final v = await iosSheet(context, title: 'Sort & Actions', actions: [
      a(sortLabel('name', 'Sort by Name'), CupertinoIcons.textformat, 'name'),
      a(sortLabel('size', 'Sort by Size'), CupertinoIcons.chart_bar, 'size'),
      a(sortLabel('modified', 'Sort by Modified'), CupertinoIcons.clock, 'modified'),
      a(sortLabel('created', 'Sort by Created'), CupertinoIcons.calendar, 'created'),
      a('Select All', CupertinoIcons.checkmark_circle, 'all'),
      a('Select None', CupertinoIcons.circle, 'none'),
      a('Refresh', CupertinoIcons.refresh, 'refresh'),
      if (!remote) a('Pick Files to Send…', CupertinoIcons.paperplane, 'pick'),
    ]);
    if (v == null) return;
    switch (v) {
      case 'refresh':
        _load();
      case 'pick':
        _pickAndSend();
      case 'all':
        setState(() => _sel
          ..clear()
          ..addAll(_view.map((e) => e.name)));
      case 'none':
        setState(_sel.clear);
      default:
        setState(() {
          if (_sortField == v) {
            _asc = !_asc;
          } else {
            _sortField = v;
            _asc = true;
          }
        });
        app.settings.setSort(side, _sortField, _asc);
    }
  }

  // ---- build ------------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    if (remote && !app.isPaired) {
      return Center(
          child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Icon(CupertinoIcons.link, size: 56, color: ios.tertiary),
                const SizedBox(height: 12),
                Text('Not Paired', style: TextStyle(fontWeight: FontWeight.w700, fontSize: 22, color: ios.label)),
                const SizedBox(height: 4),
                Text('Pair with another device on the Share tab to browse its files.', textAlign: TextAlign.center, style: TextStyle(color: ios.secondary, fontSize: 15)),
              ])));
    }
    final list = _view;
    return Column(children: [
      _header(ios),
      if (!remote) _quickAccess(ios),
      Expanded(
        child: _loading
            ? _skeleton(ios)
            : _error != null
                ? Center(
                    child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          Icon(CupertinoIcons.exclamationmark_circle, color: ios.red, size: 48),
                          const SizedBox(height: 8),
                          Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: ios.label)),
                          const SizedBox(height: 8),
                          CupertinoButton(onPressed: _load, child: const Text('Try Again')),
                        ])))
                : CustomScrollView(
                    physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
                    slivers: [
                      CupertinoSliverRefreshControl(onRefresh: () => _load(silent: true)),
                      if (list.isEmpty)
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Center(child: Text(_filter.isEmpty ? 'This folder is empty' : 'No results for "$_filter"', style: TextStyle(color: ios.secondary, fontSize: 17))),
                        )
                      else
                        SliverFixedExtentList(
                          itemExtent: 60,
                          delegate: SliverChildBuilderDelegate((c, i) => _row(list[i], ios, last: i == list.length - 1), childCount: list.length),
                        ),
                    ],
                  ),
      ),
      if (_sel.isNotEmpty) _actionBar(ios),
    ]);
  }

  Widget _iconBtn(IconData icon, VoidCallback? onTap, Ios ios, {Color? color}) => CupertinoButton(
        padding: EdgeInsets.zero,
        minimumSize: const Size(36, 36),
        onPressed: onTap,
        child: Icon(icon, size: 24, color: onTap == null ? ios.tertiary : (color ?? ios.blue)),
      );

  Widget _header(Ios ios) {
    final title = _path == '/'
        ? (remote ? (app.peerName.isEmpty ? 'Root' : app.peerName) : 'Root')
        : (_locked && _atRoot ? 'Shared Folder' : (remote ? p.posix.basename(_path) : p.basename(_path)));
    return Container(
      color: ios.bar,
      child: Column(children: [
        Row(children: [
          const SizedBox(width: 4),
          _iconBtn(CupertinoIcons.chevron_back, _atRoot ? null : _up, ios),
          Expanded(
            child: _editingPath
                ? CupertinoTextField(
                    controller: _pathCtl,
                    autofocus: true,
                    style: TextStyle(fontSize: 14, color: ios.label),
                    onSubmitted: (v) {
                      setState(() => _editingPath = false);
                      final t = remote ? _normRemote(v) : p.normalize(v.trim());
                      if (!remote && !Directory(t).existsSync()) {
                        iosAlert(context, 'Folder not found', 'That folder doesn\'t exist.');
                        return;
                      }
                      _go(t);
                    },
                  )
                : GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() {
                      _editingPath = true;
                      _pathCtl.text = _path;
                    }),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: ios.label)),
                        Text(_path, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: ios.secondary)),
                      ]),
                    ),
                  ),
          ),
          _iconBtn(CupertinoIcons.folder_badge_plus, _newFolder, ios),
          _iconBtn(_searching ? CupertinoIcons.search_circle_fill : CupertinoIcons.search, () => setState(() {
                _searching = !_searching;
                if (!_searching) _filter = '';
              }), ios),
          _iconBtn(_selectMode ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.checkmark_circle, () => setState(() {
                _selectMode = !_selectMode;
                if (!_selectMode) _sel.clear();
              }), ios),
          _iconBtn(CupertinoIcons.ellipsis_circle, _moreMenu, ios),
          const SizedBox(width: 4),
        ]),
        if (_searching)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: CupertinoSearchTextField(autofocus: true, placeholder: 'Filter this folder', onChanged: (v) => setState(() => _filter = v)),
          ),
        Container(height: Ios.hairline, color: ios.separator),
      ]),
    );
  }

  Widget _quickAccess(Ios ios) {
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
    Widget chip(String label, VoidCallback onTap, {Color? color, IconData? icon}) => Padding(
          padding: const EdgeInsets.only(right: 8),
          child: GestureDetector(
            onTap: onTap,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              decoration: BoxDecoration(color: (color ?? ios.blue).withValues(alpha: 0.14), borderRadius: BorderRadius.circular(16)),
              alignment: Alignment.center,
              child: Row(children: [
                if (icon != null) ...[Icon(icon, size: 14, color: color ?? ios.blue), const SizedBox(width: 4)],
                Text(label, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: color ?? ios.blue)),
              ]),
            ),
          ),
        );
    final chips = <Widget>[];
    for (final (label, path) in candidates) {
      if (_inRoot(path) && Directory(path).existsSync()) chips.add(chip(label, () => _go(path)));
    }
    for (final pin in app.settings.pinned) {
      if (_inRoot(pin) && Directory(pin).existsSync()) chips.add(chip(p.basename(pin), () => _go(pin), color: ios.purple, icon: CupertinoIcons.pin_fill));
    }
    if (chips.isEmpty) return const SizedBox();
    return Container(color: ios.bar, height: 44, child: ListView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.fromLTRB(12, 4, 12, 8), children: chips));
  }

  Widget _row(FtpEntry e, Ios ios, {required bool last}) {
    final pinned = !remote && e.isDir && app.settings.pinned.contains(_join(e.name));
    final (icon, color) = iconFor(e.name, e.isDir, ios, pinned: pinned);
    final selected = _sel.contains(e.name);
    final sub = [if (!e.isDir) formatSize(e.size), _date(e.modified)].where((s) => s.isNotEmpty).join('  ·  ');
    final selecting = _selectMode || _sel.isNotEmpty;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (selecting) {
          setState(() => selected ? _sel.remove(e.name) : _sel.add(e.name));
        } else if (e.isDir) {
          _go(_join(e.name));
        } else if (_canStream(e)) {
          _stream(e);
        } else if (previewKind(e.name) != null) {
          _preview(e);
        } else if (!remote) {
          OpenFilex.open(_join(e.name));
        } else {
          _context(e);
        }
      },
      onLongPress: () => _context(e),
      child: Container(
        color: selected ? ios.blue.withValues(alpha: 0.12) : ios.card,
        padding: const EdgeInsets.only(left: 14),
        child: Row(children: [
          if (selecting)
            Padding(padding: const EdgeInsets.only(right: 10), child: Icon(selected ? CupertinoIcons.checkmark_circle_fill : CupertinoIcons.circle, size: 24, color: selected ? ios.blue : ios.tertiary)),
          Icon(icon, color: color, size: 32),
          const SizedBox(width: 12),
          Expanded(
            child: Container(
              decoration: BoxDecoration(border: last ? null : Border(bottom: BorderSide(color: ios.separator, width: Ios.hairline))),
              padding: const EdgeInsets.only(right: 14),
              child: Row(children: [
                Expanded(
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(e.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 17, color: ios.label)),
                    if (sub.isNotEmpty) Text(sub, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: ios.secondary)),
                  ]),
                ),
                if (_canStream(e)) Icon(CupertinoIcons.play_circle, size: 26, color: ios.blue),
                if (e.isDir) Icon(CupertinoIcons.chevron_forward, size: 16, color: ios.tertiary),
              ]),
            ),
          ),
        ]),
      ),
    );
  }

  Widget _actionBar(Ios ios) {
    final sel = _selected();
    return Container(
      decoration: BoxDecoration(color: ios.bar, border: Border(top: BorderSide(color: ios.separator, width: Ios.hairline))),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Row(children: [
        Text('${_sel.length} selected', style: TextStyle(fontWeight: FontWeight.w600, fontSize: 15, color: ios.label)),
        CupertinoButton(padding: const EdgeInsets.symmetric(horizontal: 10), minimumSize: const Size(32, 32), onPressed: () => setState(_sel.clear), child: const Text('None')),
        const Spacer(),
        SizedBox(
          width: 190,
          child: remote
              ? IosButton(label: 'Download', icon: CupertinoIcons.cloud_download, onPressed: () => _download(sel))
              : IosButton(label: 'Send to ${app.peerName.isEmpty ? 'peer' : app.peerName}', icon: CupertinoIcons.paperplane, onPressed: app.isPaired ? () => _send(sel) : null),
        ),
      ]),
    );
  }

  Widget _skeleton(Ios ios) => ListView.builder(
        itemCount: 9,
        itemExtent: 60,
        itemBuilder: (_, i) => Container(
          color: ios.card,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(children: [
            _Shimmer(width: 32, height: 32, radius: 8, color: ios.label),
            const SizedBox(width: 12),
            Expanded(child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [_Shimmer(width: 140 + (i % 3) * 40, height: 12, radius: 6, color: ios.label), const SizedBox(height: 6), _Shimmer(width: 90, height: 9, radius: 5, color: ios.label)])),
          ]),
        ),
      );
}

class _Shimmer extends StatefulWidget {
  final double width, height, radius;
  final Color color;
  const _Shimmer({required this.width, required this.height, required this.radius, required this.color});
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
  Widget build(BuildContext context) => AnimatedBuilder(
        animation: _c,
        builder: (_, __) => Container(
            width: widget.width, height: widget.height, decoration: BoxDecoration(color: widget.color.withValues(alpha: 0.06 + 0.08 * _c.value), borderRadius: BorderRadius.circular(widget.radius))),
      );
}
