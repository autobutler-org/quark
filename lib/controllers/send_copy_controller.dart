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
Future<bool> Function(String path) copyToSend = copyFileToClipboard;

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

/// What [SendCopyController] checks a document with before it goes out as a
/// PDF. A test swaps it.
@visibleForTesting
Future<bool> Function(String path, {String? serial}) pdfToSendShowsAll =
    FilesService.pdfShowsAll;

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
/// The file streams to disk, never whole into memory, and a photo loses what
/// the account chose to remove from downloads (#4177). A copy that was never
/// handed over is deleted with the controller.
class SendCopyController extends ChangeNotifier {
  /// Creates a controller for the file at [path] on the device [serial],
  /// which goes out under its [name], in the first of its [formats].
  SendCopyController({
    required this.path,
    required this.serial,
    required String name,
    this.confirmKeepLocation,
    this.route = SendRoute.shareMenu,
  }) : _name = name,
       formats = CopyFormat.forSending(name) {
    _format = formats.firstOrNull;
  }

  /// The most a browser is asked to hold: past it the file is saved, which
  /// streams.
  static const int browserLimit = 100 * 1024 * 1024;

  /// The most [prepare] fetches before anyone asked for it: a photo or a
  /// document, not a video.
  static const int prepareLimit = 10 * 1024 * 1024;

  /// Where the file is on the Quark.
  final String path;

  /// The device it is on, or null for the internal drive.
  final String? serial;

  final String _name;

  /// What the file can go out as, the best choice first. Empty when it goes
  /// out as it is.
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
    if (!_handedOver) unawaited(_copy?.delete());
    _copy = null;
    _handedOver = false;
    _notify();
  }

  /// The name the other app gets.
  String get name => _format?.nameFor(_name) ?? _name;

  /// Asked before a photo goes out that kept its location although the
  /// account asked for it to be removed. False sends nothing. Null sends it.
  final Future<bool> Function()? confirmKeepLocation;

  /// How [send] gets the file to another app.
  final SendRoute route;

  Future<SendableCopy?>? _fetch;
  Completer<void>? _abort;
  SendableCopy? _copy;
  bool _handedOver = false;
  Object? _turn;
  SendOutcome? _outcome;
  bool _disposed = false;
  int _received = 0;
  int? _total;

  /// Whether [send] is working.
  bool get isSending => _sending;
  bool get _sending => _turn != null;

  /// What the last [send] ended in, or null when the share menu took over.
  SendOutcome? get outcome => _outcome;

  /// How much of the file has arrived, 0 to 1, or null while its size is not
  /// known.
  double? get progress => switch (_total) {
    final total? when total > 0 => (_received / total).clamp(0, 1),
    _ => null,
  };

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
      var copy = _copy ?? await _awaitPrepared();
      if (copy == null && isOn()) copy = await (_fetch = _start());
      if (!isOn()) return null;
      if (copy == null) {
        await _saveInstead();
        return null;
      }
      if (copy.locationKept && !(await confirmKeepLocation?.call() ?? true)) {
        return null;
      }
      final browser = browserSending;
      if (browser != null && !browser.tapIsFresh) {
        _outcome = SendOutcome.ready;
        return null;
      }
      _handedOver = true;
      await FilesService.keepForOtherApp(copy);
      if (route == SendRoute.clipboard) {
        if (await copyToSend(copy.path)) {
          _outcome = SendOutcome.copied;
        } else {
          await _saveInstead();
        }
        return null;
      }
      try {
        await shareThroughSystem(
          ShareParams(
            files: [XFile(copy.path, name: name)],
            sharePositionOrigin: origin == Rect.zero ? null : origin,
            downloadFallbackEnabled: false,
          ),
        );
      } catch (_) {
        if (browser == null) rethrow;
        // Either the tap ran out on the way or it will not take this type.
        if (browser.tapIsFresh) {
          await browser.save(copy.path, name);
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
    if (!_handedOver) unawaited(_copy?.delete());
    super.dispose();
  }

  /// Finds out [pdfMissesCharacters], and moves to Word when it is so and
  /// nobody asked for the PDF. A failed check leaves the PDF be.
  Future<void> _checkPdf() => _pdfCheck ??= () async {
    try {
      _pdfMissesCharacters = !await pdfToSendShowsAll(path, serial: serial);
    } catch (_) {
      return;
    }
    if (!_pdfMissesCharacters) return;
    if (!_formatPicked) _format = CopyFormat.word;
    _notify();
  }();

  Future<void> _saveInstead() async {
    final saved = await saveCopyToSend(
      path,
      serial: serial,
      fileName: name,
      format: _format,
    );
    if (saved != null) _outcome = SendOutcome.saved;
  }

  /// What [prepare] fetched or is fetching, or null when it did not.
  Future<SendableCopy?> _awaitPrepared() async {
    try {
      return await _fetch;
    } catch (_) {
      return null;
    }
  }

  /// Fetches the file. Answers null when it stopped because it is over
  /// [prepareLimit] and nobody asked for it yet, or over [browserLimit].
  Future<SendableCopy?> _start() async {
    final abort = _abort = Completer<void>();
    final format = _format;
    var tooBig = false;
    _received = 0;
    _total = null;
    try {
      final copy = await downloadCopyToSend(
        path,
        serial: serial,
        fileName: name,
        format: format,
        abortTrigger: abort.future,
        onProgress: (received, total) {
          if (abort.isCompleted) return;
          final size = total ?? received;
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
      // The sheet closed, or another format was picked.
      if (_disposed || format != _format) {
        await copy.delete();
        return null;
      }
      return _copy = copy;
    } catch (_) {
      if (tooBig) return null;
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
