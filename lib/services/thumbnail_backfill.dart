import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:quark/models/thumbnail_probe.dart';
import 'package:quark/services/client_thumbnails.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/model_thumbnails.dart';
import 'package:quark/services/pdf_thumbnails.dart';
import 'package:quark/utils/client_thumbnail_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/file_kind.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show QuarkModelMesh, ThumbnailIssue;

/// Renders the thumbnail of a video, HEIC, 3D model or PDF the Quark cannot
/// make one for, when a tile showing it comes up empty or the model is
/// opened, and uploads it (#2381, #3227). A PDF's is its first page, its
/// cover (#4888), rendered once by the first client to ask and served from
/// the Quark's cache from then on.
///
/// This is how a thumbnail reaches a file no client rendered at upload: one
/// sent from a browser that could not decode it, extracted from an archive,
/// on a USB drive, synced by a backup, or whose cached thumbnail was lost to a
/// move or rename. The Quark marks such a miss with `clientRender`.
///
/// Bounded so a grid of videos cannot swamp the phone or the Quark: only
/// tiles on screen ask, [maxConcurrent] run at once, a file version that
/// failed is not tried again this session, each attempt has [budget], and a
/// folder that refused an upload (read-only) is skipped from then on. Nothing
/// here throws or blocks the caller; it answers whether the tile should load
/// again.
///
/// A render that fails is recorded for its file, with why ([failureFor]), so
/// the tile can say so rather than look like a file with no thumbnail at all
/// (#3559): `unreadable` when the Quark could not parse the file either, and
/// otherwise a format this device cannot picture. A 3D model that renders
/// nothing — over the viewer's caps, or not a valid model — records nothing
/// and keeps its file icon, as does a PDF that will not open.
///
/// A HEIC or a video also gets a screen-sized preview (#4470), rendered from
/// the same download as its thumbnail and sent in the same request, and
/// [fillPreview] renders one alone when a viewer finds a file with a
/// thumbnail but no preview. A device that cannot decode one HEIC is not
/// asked to download another for a preview this session.
class ThumbnailBackfill {
  ThumbnailBackfill({
    Future<ThumbnailProbe> Function(String path, {String? serial, String size})?
    probe,
    Future<Uint8List> Function(String path, {String? serial})? downloadOriginal,
    Future<Uint8List?> Function(String name, Uint8List bytes)? renderFromBytes,
    Future<Uint8List?> Function(String name, Uri url)? renderVideoFromUrl,
    Future<Uint8List?> Function(String name, Uint8List bytes)? previewFromBytes,
    Future<Uint8List?> Function(String name, Uri url)? videoPreviewFromUrl,
    Uri Function(String path, {String? serial})? mediaUrl,
    Future<Uint8List?> Function(String path, {String? serial})? renderModelFile,
    Future<Uint8List?> Function(QuarkModelMesh mesh)? renderModel,
    Future<Uint8List?> Function(String path, {String? serial})? renderPdfFile,
    Future<void> Function({
      required String path,
      String? serial,
      Uint8List? thumbnail,
      Uint8List? preview,
    })?
    putThumbnail,
    this.budget = ClientThumbnailConfig.renderTimeout,
  }) : _probe = probe ?? FilesService.probeThumbnail,
       _downloadOriginal =
           downloadOriginal ?? FilesService.downloadOriginalBytes,
       _renderFromBytes = renderFromBytes ?? renderThumbnailFromBytes,
       _renderVideoFromUrl = renderVideoFromUrl ?? renderVideoThumbnailFromUrl,
       _renderPreviewFromBytes = previewFromBytes ?? renderPreviewFromBytes,
       _renderVideoPreviewFromUrl =
           videoPreviewFromUrl ?? renderVideoPreviewFromUrl,
       _mediaUrl = mediaUrl ?? FilesService.constructMediaUrl,
       _renderModelFile = renderModelFile ?? renderModelFileThumbnail,
       _renderModel = renderModel ?? renderModelThumbnail,
       _renderPdfFile = renderPdfFile ?? renderPdfFileThumbnail,
       _putThumbnail = putThumbnail ?? FilesService.putThumbnail;

  /// The app's one backfill, shared by every tile.
  static final ThumbnailBackfill instance = ThumbnailBackfill();

  /// How many files are probed, rendered and uploaded at once.
  static const maxConcurrent = 2;

  /// How long one file may take, download and render included.
  final Duration budget;

  final Future<ThumbnailProbe> Function(
    String path, {
    String? serial,
    String size,
  })
  _probe;
  final Future<Uint8List> Function(String path, {String? serial})
  _downloadOriginal;
  final Future<Uint8List?> Function(String name, Uint8List bytes)
  _renderFromBytes;
  final Future<Uint8List?> Function(String name, Uri url) _renderVideoFromUrl;
  final Future<Uint8List?> Function(String name, Uint8List bytes)
  _renderPreviewFromBytes;
  final Future<Uint8List?> Function(String name, Uri url)
  _renderVideoPreviewFromUrl;
  final Uri Function(String path, {String? serial}) _mediaUrl;
  final Future<Uint8List?> Function(String path, {String? serial})
  _renderModelFile;
  final Future<Uint8List?> Function(QuarkModelMesh mesh) _renderModel;
  final Future<Uint8List?> Function(String path, {String? serial})
  _renderPdfFile;
  final Future<void> Function({
    required String path,
    String? serial,
    Uint8List? thumbnail,
    Uint8List? preview,
  })
  _putThumbnail;

  /// File versions tried this session, as `serial|path|modTime`.
  final Set<String> _attempted = {};

  /// Why each file's render failed, by `serial|path`.
  final Map<String, ThumbnailIssue> _failures = {};

  /// Folders whose upload was refused, as `serial|folder`.
  final Set<String> _readOnlyFolders = {};

  /// Attempts in flight, by `serial|path` (and `|preview` for
  /// [fillPreview]), so two tiles share one.
  final Map<String, Future<bool>> _inFlight = {};

  /// A HEIC preview failed to render here: this device or browser cannot
  /// decode HEIC, so no more originals are downloaded to find that out again.
  bool _heicUndecodable = false;

  final Queue<Completer<void>> _waiting = Queue();
  int _running = 0;

  /// Why the last render of the file at [path] on [serial] failed, or null
  /// when none has, or the one after it succeeded.
  ThumbnailIssue? failureFor(String path, {String? serial}) =>
      _failures['${serial ?? ''}|$path'];

  /// Fills in the thumbnail of the file at [path] if the Quark has none and
  /// says a client may render it. True when the tile should load its
  /// thumbnail again: the Quark now has one. [stillWanted] is asked when the
  /// file's turn comes; a tile that has scrolled away answers false. A 3D
  /// model the viewer has already read passes its [mesh], which is drawn
  /// rather than read again.
  Future<bool> fill({
    required String path,
    String? serial,
    bool Function()? stillWanted,
    QuarkModelMesh? mesh,
  }) {
    // A JPEG XL over the server's 24 MP decode cap answers 404 with
    // clientRender: true (#4653), so allow backfill after a tile's 404 to render
    // it where the platform decodes JPEG XL and otherwise report
    // unsupportedFormat ("No preview on this device").
    if (!needsClientRender(path) && fileExtension(path) != '.jxl') {
      return Future.value(false);
    }
    if (_readOnlyFolders.contains(_folderKey(path, serial))) {
      return Future.value(false);
    }
    final key = '${serial ?? ''}|$path';
    // A block body: whenComplete waits on a future its callback returns, and
    // remove would return this very one.
    return _inFlight[key] ??= _fill(path, serial, stillWanted, mesh)
        .whenComplete(() {
          _inFlight.remove(key);
        });
  }

  Future<bool> _fill(
    String path,
    String? serial,
    bool Function()? stillWanted,
    QuarkModelMesh? mesh,
  ) async {
    final key = '${serial ?? ''}|$path';
    await _acquire();
    try {
      if (stillWanted != null && !stillWanted()) return false;
      final probe = await _probe(path, serial: serial);
      if (probe.served) return true;
      if (!probe.clientRender) return false;
      if (!_attempted.add('$key|${probe.modTime}')) return false;
      Uint8List? thumbnail;
      Uint8List? preview;
      try {
        (thumbnail, preview) = await _render(
          path,
          serial,
          mesh,
        ).timeout(budget);
      } catch (e) {
        debugPrint('[thumbnail_backfill.dart] Cannot render $path: $e');
      }
      // A model the viewer would not draw keeps its icon (#3227), and a PDF
      // that will not open gets the cover the client draws (#4888).
      if (thumbnail == null && (isRenderedModel(path) || isRenderedPdf(path))) {
        return false;
      }
      if (thumbnail == null) {
        _failures[key] = probe.reason == 'unreadable'
            ? ThumbnailIssue.unreadable
            : ThumbnailIssue.unsupportedFormat;
        return false;
      }
      _failures.remove(key);
      await _putThumbnail(
        path: path,
        serial: serial,
        thumbnail: thumbnail,
        preview: preview,
      );
      return true;
    } on ApiException catch (e) {
      if (e.statusCode == 403) _readOnlyFolders.add(_folderKey(path, serial));
      return false;
    } catch (e) {
      debugPrint('[thumbnail_backfill.dart] No thumbnail for $path: $e');
      return false;
    } finally {
      _release();
    }
  }

  /// The thumbnail of the file at [path] and, for a HEIC or a video, its
  /// preview, rendered from one download. A model and a PDF have no preview.
  Future<(Uint8List?, Uint8List?)> _render(
    String path,
    String? serial,
    QuarkModelMesh? mesh,
  ) async {
    final name = path.split('/').last;
    if (isRenderedModel(name)) {
      final thumbnail = mesh != null
          ? await _renderModel(mesh)
          : await _renderModelFile(path, serial: serial);
      return (thumbnail, null);
    }
    // Read by range, as the viewer reads it: only what page 1 needs.
    if (isRenderedPdf(name)) {
      return (await _renderPdfFile(path, serial: serial), null);
    }
    if (fileKindForName(name) == FileKind.video) {
      // Streamed: the platform reads only what the frame needs.
      final url = _mediaUrl(path, serial: serial);
      final thumbnail = await _renderVideoFromUrl(name, url);
      if (thumbnail == null) return (null, null);
      return (thumbnail, await _renderVideoPreviewFromUrl(name, url));
    }
    // A HEIC is a few MB, and no decoder here takes it as a stream.
    final bytes = await _downloadOriginal(path, serial: serial);
    final thumbnail = await _renderFromBytes(name, bytes);
    if (thumbnail == null) return (null, null);
    return (thumbnail, await _renderPreviewFromBytes(name, bytes));
  }

  /// Fills in the screen-sized preview of the HEIC or video at [path] if the
  /// Quark has none and says a client may render it (#4470). True when the
  /// Quark now has one to serve. Bounded as [fill] is: one attempt per file
  /// version this session, [maxConcurrent] at once, within [budget].
  Future<bool> fillPreview({required String path, String? serial}) {
    if (!wantsClientPreview(path)) return Future.value(false);
    final isVideo = fileKindForName(path) == FileKind.video;
    if (!isVideo && _heicUndecodable) return Future.value(false);
    if (_readOnlyFolders.contains(_folderKey(path, serial))) {
      return Future.value(false);
    }
    final key = '${serial ?? ''}|$path|preview';
    return _inFlight[key] ??= _fillPreview(path, serial, isVideo, key)
        .whenComplete(() {
          _inFlight.remove(key);
        });
  }

  Future<bool> _fillPreview(
    String path,
    String? serial,
    bool isVideo,
    String key,
  ) async {
    await _acquire();
    try {
      final probe = await _probe(path, serial: serial, size: 'preview');
      if (probe.served) return true;
      if (!probe.clientRender) return false;
      if (!_attempted.add('$key|${probe.modTime}')) return false;
      final name = path.split('/').last;
      Uint8List? preview;
      try {
        preview =
            await (isVideo
                    ? _renderVideoPreviewFromUrl(
                        name,
                        _mediaUrl(path, serial: serial),
                      )
                    : _downloadOriginal(
                        path,
                        serial: serial,
                      ).then((bytes) => _renderPreviewFromBytes(name, bytes)))
                .timeout(budget);
      } catch (e) {
        debugPrint('[thumbnail_backfill.dart] Cannot render $path: $e');
      }
      if (preview == null) {
        if (!isVideo) _heicUndecodable = true;
        return false;
      }
      await _putThumbnail(path: path, serial: serial, preview: preview);
      return true;
    } on ApiException catch (e) {
      if (e.statusCode == 403) _readOnlyFolders.add(_folderKey(path, serial));
      return false;
    } catch (e) {
      debugPrint('[thumbnail_backfill.dart] No preview for $path: $e');
      return false;
    } finally {
      _release();
    }
  }

  String _folderKey(String path, String? serial) {
    final slash = path.lastIndexOf('/');
    return '${serial ?? ''}|${slash < 0 ? '' : path.substring(0, slash)}';
  }

  Future<void> _acquire() {
    if (_running < maxConcurrent) {
      _running++;
      return Future.value();
    }
    final turn = Completer<void>();
    _waiting.add(turn);
    return turn.future;
  }

  void _release() {
    if (_waiting.isNotEmpty) {
      _waiting.removeFirst().complete();
    } else {
      _running--;
    }
  }
}
