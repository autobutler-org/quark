import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:quark/models/copy_format.dart';
import 'package:quark/services/file_clipboard.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/browser_sending.dart';
import 'package:share_plus/share_plus.dart';

/// What [SendCopyController] downloads with. A test, which has no Quark, swaps it.
@visibleForTesting
Future<SendableCopy> Function(
  String path, {
  String? serial,
  required String fileName,
  CopyFormat? format,
  Future<void>? abortTrigger,
  void Function(int received, int? total)? onProgress,
})
downloadCopyToSend = FilesService.downloadForSending;

/// What [SendCopyController] opens the system share menu with. A test, which has no
/// share menu, swaps it.
@visibleForTesting
Future<ShareResult> Function(ShareParams params) shareThroughSystem =
    SharePlus.instance.share;

/// What [SendCopyController] copies with on Linux. A test swaps it.
@visibleForTesting
Future<bool> Function(List<String> paths) copyToSend = copyFilesToClipboard;

/// What [SendCopyController] saves with where there is no share menu. A test
/// swaps it.
@visibleForTesting
Future<SavedDownload?> Function(
  String path, {
  String? serial,
  required String fileName,
  CopyFormat? format,
})
saveCopyToSend = FilesService.saveCopy;

/// What [SendCopyController] saves several files with, as one zip, where there
/// is no share menu. A test swaps it.
@visibleForTesting
Future<String?> Function(List<({String serial, String filePath})> paths)
saveSeveralToSend = FilesService.saveSelectionZip;

/// What [SendCopyController] checks a document with before it goes out as a
/// PDF. A test swaps it.
@visibleForTesting
Future<bool> Function(String path, {String? serial}) pdfToSendShowsAll =
    FilesService.pdfShowsAll;

/// A file or folder to send: where it is on the Quark, the device it is on or
/// null for the internal drive, and the name it goes out under.
typedef SendItem = ({String path, String? serial, String name, bool isFolder});

/// How a device gets a file to another app.
enum SendRoute {
  /// Through a share menu, the system's or the browser's.
  shareMenu,

  /// On the clipboard, to paste into an email or a chat: Linux, whose share
  /// menu takes only text.
  clipboard,

  /// Saved to the device, to attach by hand: a browser with no share menu.
  save,
}

/// What [SendCopyController.send] ended in when the file did not go straight
/// to the share menu.
enum SendOutcome {
  /// The file is here, and the browser wants another tap to open its menu.
  ready,

  /// The file is on the clipboard, for the user to paste.
  copied,

  /// The file was saved to this device, for the user to attach by hand.
  saved,
}

/// Hands a file to another app through the system's share menu, for the share
/// sheet (#5873).
///
/// In a browser ([browserSending]) three things can get in the way. It opens
/// its menu only shortly after a tap, so after a long fetch [outcome] is
/// [SendOutcome.ready] and the next [send] opens it. It refuses some file
/// types, and it holds the file in memory, so one it will not take or one over
/// [browserLimit] is saved instead. A device with no share menu takes another
/// [route].
///
/// [prepare] fetches a small file as the sheet opens, so the menu appears at
/// once when [send] is called. A bigger one waits for [send], which shows
/// [progress] and can be called off with [cancel]. Either way there is one
/// fetch: [send] takes over the one [prepare] started.
///
/// A document with characters a PDF cannot show goes out as Word instead
/// (#5886), unless the user picks PDF all the same.
///
/// [SendCopyController.several] sends a selection the same way (#5898), each
/// file on its own rather than in a zip, and each Quark file in the format it
/// would go out in alone.
///
/// The file streams to disk, never whole into memory, and a photo loses what
/// the account chose to remove from downloads (#4177). A copy that was never
/// handed over is deleted with the controller.
class SendCopyController extends ChangeNotifier {
  /// Creates a controller for the file at [path] on the device [serial],
  /// which goes out under its [name], in the first of its [formats].
  SendCopyController({
    required String path,
    required String? serial,
    required String name,
    this.confirmKeepLocation,
    this.route = SendRoute.shareMenu,
  }) : items = [(path: path, serial: serial, name: name, isFolder: false)],
       formats = CopyFormat.forSending(name) {
    _format = formats.firstOrNull;
  }

  /// Creates a controller for all of [items], at least one.
  SendCopyController.several({
    required this.items,
    this.confirmKeepLocation,
    this.route = SendRoute.shareMenu,
  }) : assert(items.isNotEmpty),
       formats = const [];

  /// The most a browser is asked to hold: past it the file is saved, which
  /// streams.
  static const int browserLimit = 100 * 1024 * 1024;

  /// The most [prepare] fetches before anyone asked for it: a photo or a
  /// document, not a video.
  static const int prepareLimit = 10 * 1024 * 1024;

  /// What goes out.
  final List<SendItem> items;

  /// What the file can go out as, the best choice first. Empty when it goes
  /// out as it is, or when there are several.
  final List<CopyFormat> formats;

  /// What it goes out as, or null with no [formats].
  CopyFormat? get format => _format;
  CopyFormat? _format;
  bool _formatPicked = false;

  /// Whether a PDF of the document would have boxes for some characters.
  /// False until that is known.
  bool get pdfMissesCharacters => _pdfMissesCharacters;
  bool _pdfMissesCharacters = false;
  Future<void>? _pdfCheck;

  /// Sends it as [format] from now on. Ignored while [isSending].
  void setFormat(CopyFormat format) {
    if (_sending) return;
    _formatPicked = true;
    if (format == _format) return;
    _format = format;
    _outcome = null;
    _abort?.complete();
    _abort = null;
    _fetch = null;
    _deleteUnsent();
    _copies = null;
    _handedOver = false;
    _notify();
  }

  /// The name the other app gets for the first of [items].
  String get name => _nameAs(items.first, _format);

  String _nameAs(SendItem item, CopyFormat? format) =>
      format?.nameFor(item.name) ?? item.name;

  /// Asked before a photo goes out that kept its location although the
  /// account asked for it to be removed. False sends nothing. Null sends it.
  final Future<bool> Function()? confirmKeepLocation;

  /// How [send] gets the file to another app.
  final SendRoute route;

  Future<List<SendableCopy>?>? _fetch;
  Completer<void>? _abort;
  List<SendableCopy>? _copies;

  /// What the other app gets each of [_copies] as.
  List<String> _names = const [];
  bool _handedOver = false;
  Object? _turn;
  SendOutcome? _outcome;
  bool _disposed = false;
  int _finished = 0;
  int _received = 0;
  int? _total;

  /// Whether [send] is working.
  bool get isSending => _sending;
  bool get _sending => _turn != null;

  /// What the last [send] ended in, or null when the share menu took over.
  SendOutcome? get outcome => _outcome;

  /// Whether the share menu took the last [send] over, which leaves nothing
  /// more to say.
  bool get wentOut => _handedOver && !_sending && _outcome == null;

  /// How much has arrived, 0 to 1, each of several files counting the same, or
  /// null while the size of a single one is not known.
  double? get progress {
    final double? current = switch (_total) {
      final total? when total > 0 => (_received / total).clamp(0, 1),
      _ => null,
    };
    return items.length == 1
        ? current
        : (_finished + (current ?? 0)) / items.length;
  }

  /// Whether [cancel] can still stop the sending: while the file arrives.
  bool get canCancel => _sending && _abort != null;

  /// Fetches the file ahead of [send] when it is no bigger than
  /// [prepareLimit]. A failure is left for [send] to run into. A PDF waits
  /// for [send], since building one keeps this device busy, but whether it
  /// would show everything is checked now.
  Future<void> prepare() async {
    if (_format == CopyFormat.pdf) await _checkPdf();
    if (_disposed) return;
    if (route == SendRoute.save || _format == CopyFormat.pdf) return;
    try {
      await (_fetch ??= _start());
    } catch (_) {
      // Nobody asked for the file yet.
    }
  }

  /// Opens the share menu with the file, anchored on an iPad at [origin].
  /// Returns why it failed, raw for the caller to compose, or null when it
  /// went out or was canceled.
  Future<Object?> send(Rect origin) async {
    if (_sending) return null;
    // A canceled send can still be winding down when the next one starts.
    final turn = _turn = Object();
    bool isOn() => identical(_turn, turn);
    _outcome = null;
    _notify();
    try {
      if (_format == CopyFormat.pdf) await _checkPdf();
      if (!isOn()) return null;
      if (route == SendRoute.save) {
        await _saveInstead();
        return null;
      }
      var copies = _copies ?? await _awaitPrepared();
      if (copies == null && isOn()) copies = await (_fetch = _start());
      if (!isOn()) return null;
      if (copies == null) {
        await _saveInstead();
        return null;
      }
      if (copies.any((copy) => copy.locationKept) &&
          !(await confirmKeepLocation?.call() ?? true)) {
        return null;
      }
      final browser = browserSending;
      if (browser != null && !browser.tapIsFresh) {
        _outcome = SendOutcome.ready;
        return null;
      }
      _handedOver = true;
      await FilesService.keepForOtherApp(copies);
      if (route == SendRoute.clipboard) {
        if (await copyToSend([for (final copy in copies) copy.path])) {
          _outcome = SendOutcome.copied;
        } else {
          await _saveInstead();
        }
        return null;
      }
      try {
        await shareThroughSystem(
          ShareParams(
            files: [
              for (final (i, copy) in copies.indexed)
                XFile(copy.path, name: _names[i]),
            ],
            sharePositionOrigin: origin == Rect.zero ? null : origin,
            downloadFallbackEnabled: false,
          ),
        );
      } catch (_) {
        if (browser == null) rethrow;
        // Either the tap ran out on the way or it will not take this type.
        if (browser.tapIsFresh) {
          for (final (i, copy) in copies.indexed) {
            await browser.save(copy.path, _names[i]);
          }
          _outcome = SendOutcome.saved;
        } else {
          _outcome = SendOutcome.ready;
        }
      }
      return null;
    } catch (e) {
      return isOn() ? e : null;
    } finally {
      if (isOn()) _turn = null;
      _notify();
    }
  }

  /// Stops [send] while the file is still arriving.
  void cancel() {
    if (!canCancel) return;
    _turn = null;
    _abort?.complete();
    _abort = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _turn = null;
    _abort?.complete();
    _abort = null;
    _deleteUnsent();
    super.dispose();
  }

  void _deleteUnsent() {
    if (!_handedOver) unawaited(_deleteAll(_copies ?? const []));
  }

  static Future<void> _deleteAll(List<SendableCopy> copies) =>
      Future.wait([for (final copy in copies) copy.delete()]);

  /// Finds out [pdfMissesCharacters], and moves to Word when it is so and
  /// nobody asked for the PDF. A failed check leaves the PDF be.
  Future<void> _checkPdf() => _pdfCheck ??= () async {
    try {
      _pdfMissesCharacters = !await _pdfShows(items.first);
    } catch (_) {
      return;
    }
    if (!_pdfMissesCharacters) return;
    if (!_formatPicked) _format = CopyFormat.word;
    _notify();
  }();

  static Future<bool> _pdfShows(SendItem item) =>
      pdfToSendShowsAll(item.path, serial: item.serial);

  /// What [item], one of several, goes out as: the best that shows all of it.
  static Future<CopyFormat?> _formatFor(SendItem item) async {
    final format = CopyFormat.forSending(item.name).firstOrNull;
    if (format != CopyFormat.pdf) return format;
    try {
      return await _pdfShows(item) ? format : CopyFormat.word;
    } catch (_) {
      return format;
    }
  }

  Future<void> _saveInstead() async {
    // One zip takes one save dialog. It holds files as the Quark stores them,
    // so a folder or a Quark file is saved by itself, as something others open.
    if (items.length > 1 &&
        items.length <= FilesService.maxSelectionZipPaths &&
        items.every(
          (item) => !item.isFolder && CopyFormat.forSending(item.name).isEmpty,
        )) {
      final savedAt = await saveSeveralToSend([
        for (final item in items)
          (serial: item.serial ?? '', filePath: item.path),
      ]);
      // A browser never says where it put the file.
      if (savedAt != null || browserSending != null) {
        _outcome = SendOutcome.saved;
      }
      return;
    }
    for (final item in items) {
      final format = items.length == 1 ? _format : await _formatFor(item);
      final saved = await saveCopyToSend(
        item.path,
        serial: item.serial,
        fileName: _nameAs(item, format),
        format: format,
      );
      // Calling one save dialog off calls off the rest.
      if (saved == null) return;
      _outcome = SendOutcome.saved;
    }
  }

  /// What [prepare] fetched or is fetching, or null when it did not.
  Future<List<SendableCopy>?> _awaitPrepared() async {
    try {
      return await _fetch;
    } catch (_) {
      return null;
    }
  }

  /// Fetches the files, one after another. Answers null when it stopped because it is over
  /// [prepareLimit] and nobody asked for it yet, or over [browserLimit].
  Future<List<SendableCopy>?> _start() async {
    final abort = _abort = Completer<void>();
    final picked = _format;
    final copies = <SendableCopy>[];
    final names = <String>[];
    var tooBig = false;
    var earlier = 0;
    _finished = 0;
    try {
      for (final item in items) {
        _received = 0;
        _total = null;
        final format = items.length == 1 ? picked : await _formatFor(item);
        if (abort.isCompleted) throw const _Stopped();
        final name = _nameAs(item, format);
        final copy = await downloadCopyToSend(
          item.path,
          serial: item.serial,
          fileName: name,
          format: format,
          abortTrigger: abort.future,
          onProgress: (received, total) {
            if (abort.isCompleted) return;
            final size = earlier + (total ?? received);
            if (!_sending && size > prepareLimit ||
                browserSending != null && size > browserLimit) {
              tooBig = true;
              abort.complete();
              return;
            }
            final shown = (progress ?? 0) * 100 ~/ 1;
            final sized = _total == null && total != null;
            _received = received;
            _total = total;
            // A big file arrives in tens of thousands of pieces.
            if (_sending && (sized || (progress ?? 0) * 100 ~/ 1 != shown)) {
              _notify();
            }
          },
        );
        copies.add(copy);
        names.add(name);
        earlier += _received;
        if (items.length > 1) {
          _finished++;
          _received = 0;
          _total = null;
          _notify();
        }
        // The sheet closed, or another format was picked.
        if (_disposed || picked != _format) throw const _Stopped();
      }
      _names = names;
      return _copies = copies;
    } catch (e) {
      await _deleteAll(copies);
      if (tooBig || e is _Stopped) return null;
      rethrow;
    } finally {
      if (identical(_abort, abort)) _abort = null;
      _notify();
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }
}

/// Ends a fetch nobody wants any more.
class _Stopped implements Exception {
  const _Stopped();
}
