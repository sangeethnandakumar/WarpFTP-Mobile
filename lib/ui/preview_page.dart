import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart' show Colors, LinearProgressIndicator, Material;
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:pdfx/pdfx.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:video_player/video_player.dart';

import '../app_state.dart';
import '../core/format.dart';
import '../ftp/ftp_client.dart';
import '../services/app_log.dart';
import '../transfers/zip.dart';
import 'ios.dart';

enum PreviewKind { image, video, pdf, zip }

/// Which in-app viewer handles [name], or null when the file has to be opened externally.
PreviewKind? previewKind(String name) {
  final e = p.extension(name).replaceFirst('.', '').toLowerCase();
  const image = {'jpg', 'jpeg', 'png', 'gif', 'bmp', 'webp', 'heic', 'heif'};
  const video = {'mp4', 'mov', 'm4v', 'webm', 'mkv', '3gp'};
  if (image.contains(e)) return PreviewKind.image;
  // video_player has no Windows / Linux implementation: those fall back to the system player.
  if (video.contains(e) && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) return PreviewKind.video;
  if (e == 'pdf') return PreviewKind.pdf;
  if (e == 'zip') return PreviewKind.zip;
  return null;
}

/// Opens [name] in the in-app previewer. Pass [localPath] for a file on this device, or [remotePath]
/// for one on the paired device (it is fetched to a cache folder first, with a progress dialog).
Future<void> openPreview(BuildContext context, AppState app, {required String name, String? localPath, String? remotePath, int size = 0}) async {
  final kind = previewKind(name);
  var path = localPath;
  if (path == null) {
    if (remotePath == null) return;
    path = await _fetchRemote(context, app, remotePath, name, size);
    if (path == null || !context.mounted) return;
  }
  if (kind == null) {
    final r = await OpenFilex.open(path);
    if (r.type != ResultType.done && context.mounted) await iosAlert(context, 'Can\'t open', 'No app can open this file.');
    return;
  }
  await Navigator.of(context, rootNavigator: true).push(CupertinoPageRoute<void>(builder: (_) => PreviewPage(app: app, path: path!, name: name, kind: kind)));
}

/// Downloads a remote file into the preview cache and returns its local path (null if cancelled / failed).
Future<String?> _fetchRemote(BuildContext context, AppState app, String remotePath, String name, int size) async {
  final dir = Directory(p.join(app.tempDir, 'preview'));
  try {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
  } catch (_) {}
  final out = File(p.join(dir.path, name));
  final token = CancelToken();
  final progress = ValueNotifier<int>(0);
  var dialogOpen = true;
  unawaited(showCupertinoDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (c) => _FetchDialog(name: name, total: size, progress: progress, onCancel: () {
      token.cancel();
      Navigator.of(c).pop();
      dialogOpen = false;
    }),
  ));
  try {
    await app.remote((c) async {
      // Cancelling drops the control connection too; the session reconnects on its next operation.
      token.onCancel(c.close);
      await c.download(remotePath, out, cancel: token, onBytes: (n) => progress.value += n);
    });
    if (token.isCancelled) return null;
    return out.path;
  } catch (e, st) {
    if (!token.isCancelled) {
      appLog.error('preview', e, st, 'Fetching "$remotePath" for preview failed');
      if (context.mounted) {
        if (dialogOpen) Navigator.of(context, rootNavigator: true).pop();
        dialogOpen = false;
        await iosAlert(context, 'Couldn\'t load the file', '$e');
      }
    }
    return null;
  } finally {
    if (dialogOpen && context.mounted) Navigator.of(context, rootNavigator: true).pop();
    progress.dispose();
  }
}

class _FetchDialog extends StatelessWidget {
  final String name;
  final int total;
  final ValueNotifier<int> progress;
  final VoidCallback onCancel;
  const _FetchDialog({required this.name, required this.total, required this.progress, required this.onCancel});

  @override
  Widget build(BuildContext context) {
    return CupertinoAlertDialog(
      title: const Text('Loading preview'),
      content: Padding(
        padding: const EdgeInsets.only(top: 10),
        child: ValueListenableBuilder<int>(
          valueListenable: progress,
          builder: (_, v, _) => Column(mainAxisSize: MainAxisSize.min, children: [
            Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 10),
            Material(
              color: Colors.transparent,
              child: LinearProgressIndicator(value: total > 0 ? (v / total).clamp(0.0, 1.0) : null),
            ),
            const SizedBox(height: 6),
            Text(total > 0 ? '${formatSize(v)} of ${formatSize(total)}' : formatSize(v), style: const TextStyle(fontSize: 12)),
          ]),
        ),
      ),
      actions: [CupertinoDialogAction(onPressed: onCancel, child: const Text('Cancel'))],
    );
  }
}

// ----------------------------------------------------------------------------------------

class PreviewPage extends StatelessWidget {
  final AppState app;
  final String path, name;
  final PreviewKind kind;
  const PreviewPage({super.key, required this.app, required this.path, required this.name, required this.kind});

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    final Widget body = switch (kind) {
      PreviewKind.image => _ImageView(path: path),
      PreviewKind.video => _VideoView(path: path),
      PreviewKind.pdf => _PdfView(path: path),
      PreviewKind.zip => _ZipView(app: app, path: path),
    };
    return CupertinoPageScaffold(
      backgroundColor: kind == PreviewKind.image || kind == PreviewKind.video ? Colors.black : ios.bg,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: ios.bar,
        border: Border(bottom: BorderSide(color: ios.separator, width: Ios.hairline)),
        middle: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size(32, 32),
          onPressed: () => SharePlus.instance.share(ShareParams(files: [XFile(path)])),
          child: const Icon(CupertinoIcons.share, size: 22),
        ),
      ),
      child: SafeArea(child: body),
    );
  }
}

Widget _unsupported(BuildContext context, String path, Object? error) {
  final ios = Ios.of(context);
  return Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(CupertinoIcons.exclamationmark_circle, size: 48, color: ios.tertiary),
        const SizedBox(height: 10),
        Text('Can\'t preview this file', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: ios.label)),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 6), child: Text('$error', textAlign: TextAlign.center, style: TextStyle(color: ios.secondary, fontSize: 13))),
        CupertinoButton(onPressed: () => OpenFilex.open(path), child: const Text('Open With…')),
      ]),
    ),
  );
}

class _ImageView extends StatelessWidget {
  final String path;
  const _ImageView({required this.path});
  @override
  Widget build(BuildContext context) => InteractiveViewer(
        maxScale: 8,
        child: Center(child: Image.file(File(path), errorBuilder: (c, e, _) => _unsupported(c, path, e))),
      );
}

class _PdfView extends StatefulWidget {
  final String path;
  const _PdfView({required this.path});
  @override
  State<_PdfView> createState() => _PdfViewState();
}

class _PdfViewState extends State<_PdfView> {
  late final PdfControllerPinch _c = PdfControllerPinch(document: PdfDocument.openFile(widget.path));

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PdfViewPinch(
        controller: _c,
        onDocumentError: (e) => appLog.error('preview', e, StackTrace.current, 'PDF failed to open'),
        builders: PdfViewPinchBuilders<DefaultBuilderOptions>(
          options: const DefaultBuilderOptions(),
          documentLoaderBuilder: (_) => const Center(child: CupertinoActivityIndicator()),
          pageLoaderBuilder: (_) => const Center(child: CupertinoActivityIndicator()),
          errorBuilder: (c, e) => _unsupported(c, widget.path, e),
        ),
      );
}

class _VideoView extends StatefulWidget {
  /// A local file, or (streaming) an HTTP [uri] served by the other device.
  final String? path;
  final Uri? uri;
  /// Streaming only: offered when the stream cannot be played (download it and play the copy instead).
  final VoidCallback? onDownload;
  const _VideoView({this.path, this.uri, this.onDownload});
  @override
  State<_VideoView> createState() => _VideoViewState();
}

class _VideoViewState extends State<_VideoView> {
  late final VideoPlayerController _c = widget.uri != null ? VideoPlayerController.networkUrl(widget.uri!) : VideoPlayerController.file(File(widget.path!));
  Object? _error;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _c.initialize().then((_) {
      if (!mounted) return;
      setState(() => _ready = true);
      _c.play();
    }).catchError((Object e) {
      appLog.error('preview', e, StackTrace.current, widget.uri != null ? 'Streaming video failed' : 'Playing video failed');
      if (mounted) setState(() => _error = e);
    });
    _c.addListener(() {
      if (mounted) setState(() {});
      final err = _c.value.errorDescription;
      if (err != null && _error == null && mounted) setState(() => _error = err);
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  String _t(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

  @override
  Widget build(BuildContext context) {
    if (_error != null) {
      if (widget.uri != null) return _streamFailed(context, _error, widget.onDownload);
      return _unsupported(context, widget.path!, _error);
    }
    if (!_ready) return const Center(child: CupertinoActivityIndicator(color: Colors.white));
    final v = _c.value;
    return Column(children: [
      Expanded(child: Center(child: AspectRatio(aspectRatio: v.aspectRatio, child: VideoPlayer(_c)))),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        child: Row(children: [
          CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size(40, 40),
            onPressed: () => v.isPlaying ? _c.pause() : _c.play(),
            child: Icon(v.isPlaying ? CupertinoIcons.pause_fill : CupertinoIcons.play_fill, color: Colors.white),
          ),
          Text(_t(v.position), style: const TextStyle(color: Colors.white, fontSize: 12)),
          Expanded(
            child: CupertinoSlider(
              value: v.position.inMilliseconds.clamp(0, v.duration.inMilliseconds).toDouble(),
              max: v.duration.inMilliseconds.toDouble().clamp(1, double.infinity),
              onChanged: (x) => _c.seekTo(Duration(milliseconds: x.toInt())),
            ),
          ),
          Text(_t(v.duration), style: const TextStyle(color: Colors.white, fontSize: 12)),
        ]),
      ),
    ]);
  }
}

Widget _streamFailed(BuildContext context, Object? error, VoidCallback? onDownload) {
  return Center(
    child: Padding(
      padding: const EdgeInsets.all(28),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(CupertinoIcons.exclamationmark_circle, size: 48, color: Colors.white54),
        const SizedBox(height: 10),
        const Text('Can\'t stream this video', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.white)),
        Padding(padding: const EdgeInsets.only(top: 6), child: Text('$error', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white54, fontSize: 13))),
        if (onDownload != null) CupertinoButton(onPressed: onDownload, child: const Text('Download and Play Instead')),
      ]),
    ),
  );
}

/// Plays a video that lives on the paired device by streaming it over HTTP (no full download first).
class VideoStreamPage extends StatefulWidget {
  final AppState app;
  final Uri uri;
  final String name;
  final VoidCallback? onDownload;
  const VideoStreamPage({super.key, required this.app, required this.uri, required this.name, this.onDownload});
  @override
  State<VideoStreamPage> createState() => _VideoStreamPageState();
}

class _VideoStreamPageState extends State<VideoStreamPage> {
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    widget.app.addListener(_check);
  }

  @override
  void dispose() {
    widget.app.removeListener(_check);
    super.dispose();
  }

  /// Unpair / bye / socket closed: stop playing (popping the page disposes the player).
  void _check() {
    if (!_closing && !widget.app.isPaired && mounted) {
      _closing = true;
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    return CupertinoPageScaffold(
      backgroundColor: Colors.black,
      navigationBar: CupertinoNavigationBar(
        backgroundColor: ios.bar,
        border: Border(bottom: BorderSide(color: ios.separator, width: Ios.hairline)),
        middle: Text(widget.name, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
      child: SafeArea(
        child: _VideoView(
          uri: widget.uri,
          onDownload: widget.onDownload == null
              ? null
              : () {
                  Navigator.of(context).pop();
                  widget.onDownload!();
                },
        ),
      ),
    );
  }
}

/// Video types the platform's player handles when streamed (iOS' AVPlayer: no mkv / avi / webm).
bool streamableVideo(String name) {
  final e = p.extension(name).replaceFirst('.', '').toLowerCase();
  if (Platform.isIOS) return const {'mp4', 'm4v', 'mov'}.contains(e);
  return const {'mp4', 'm4v', 'mov', 'mkv', 'webm', '3gp'}.contains(e);
}

/// Streams [ftpPath] from the paired device and plays it. Desktop has no in-app player, so the
/// stream URL opens in the system's default player instead.
Future<void> playStream(BuildContext context, AppState app, {required String name, required String ftpPath, int size = 0}) async {
  final uri = app.streamUri(ftpPath);
  if (uri == null) {
    await openPreview(context, app, name: name, remotePath: ftpPath, size: size);
    return;
  }
  if (!(Platform.isAndroid || Platform.isIOS || Platform.isMacOS)) {
    try {
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) throw 'No player available';
    } catch (e, st) {
      appLog.error('preview', e, st, 'Opening the stream failed');
      if (context.mounted) await iosAlert(context, 'Couldn\'t play the video', '$e');
    }
    return;
  }
  await Navigator.of(context, rootNavigator: true).push(CupertinoPageRoute<void>(
    builder: (_) => VideoStreamPage(
      app: app,
      uri: uri,
      name: name,
      onDownload: () {
        if (context.mounted) openPreview(context, app, name: name, remotePath: ftpPath, size: size);
      },
    ),
  ));
}

class _ZipView extends StatefulWidget {
  final AppState app;
  final String path;
  const _ZipView({required this.app, required this.path});
  @override
  State<_ZipView> createState() => _ZipViewState();
}

class _ZipViewState extends State<_ZipView> {
  List<ZipEntryInfo>? _entries;
  Object? _error;

  @override
  void initState() {
    super.initState();
    listZipEntries(widget.path).then((l) {
      l.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
      if (mounted) setState(() => _entries = l);
    }).catchError((Object e, StackTrace st) {
      appLog.error('preview', e, st, 'Reading zip failed');
      if (mounted) setState(() => _error = e);
    });
  }

  Future<void> _open(ZipEntryInfo e) async {
    if (e.isDir) return;
    final out = File(p.join(widget.app.tempDir, 'preview', 'zip', e.name));
    try {
      await extractZipEntry(widget.path, e.name, out);
    } catch (ex, st) {
      appLog.error('preview', ex, st, 'Extracting "${e.name}" failed');
      if (mounted) await iosAlert(context, 'Couldn\'t open the file', '$ex');
      return;
    }
    if (!mounted) return;
    await openPreview(context, widget.app, name: p.basename(e.name), localPath: out.path);
  }

  @override
  Widget build(BuildContext context) {
    final ios = Ios.of(context);
    if (_error != null) return _unsupported(context, widget.path, _error);
    final list = _entries;
    if (list == null) return const Center(child: CupertinoActivityIndicator());
    if (list.isEmpty) return Center(child: Text('This zip is empty', style: TextStyle(color: ios.secondary, fontSize: 17)));
    return ListView.builder(
      itemCount: list.length,
      itemExtent: 52,
      itemBuilder: (c, i) {
        final e = list[i];
        final base = p.posix.basename(e.name.endsWith('/') ? e.name.substring(0, e.name.length - 1) : e.name);
        final depth = '/'.allMatches(e.isDir ? e.name.substring(0, e.name.length - 1) : e.name).length;
        final canOpen = !e.isDir;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: canOpen ? () => _open(e) : null,
          child: Container(
            color: ios.card,
            padding: EdgeInsets.only(left: 14.0 + depth * 16, right: 14),
            child: Row(children: [
              Icon(e.isDir ? CupertinoIcons.folder_fill : CupertinoIcons.doc, size: 24, color: e.isDir ? const Color(0xFF4DA3FF) : ios.gray),
              const SizedBox(width: 10),
              Expanded(child: Text(base, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 16, color: ios.label))),
              if (!e.isDir) Text(formatSize(e.size), style: TextStyle(fontSize: 13, color: ios.secondary)),
              if (canOpen && previewKind(base) != null) Padding(padding: const EdgeInsets.only(left: 6), child: Icon(CupertinoIcons.chevron_forward, size: 14, color: ios.tertiary)),
            ]),
          ),
        );
      },
    );
  }
}
