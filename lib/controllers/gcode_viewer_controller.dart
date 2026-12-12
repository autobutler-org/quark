// cspell:ignore gcode toolpath
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/code_viewer_controller.dart';
import 'package:quark/services/code_viewer_service.dart';
import 'package:quark/utils/gcode_viewer_config.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Lets the UI draw a frame between two slices of parsing; a test passes
/// one that returns at once.
typedef YieldToUiFn = Future<void> Function();

Future<void> _yieldToUi() => Future<void>.delayed(Duration.zero);

/// State behind the G-code toolpath viewer for the file at [path] (#3229):
/// the toolpath grouped by layer, the layer showing, whether travel moves
/// show, how far reading has got, and why it failed.
///
/// The file is never held whole. It is read [chunkBytes] at a time with
/// ranged reads, and each chunk goes through a `QuarkGcodeParser`, which
/// keeps the moves and drops the text, in [sliceBytes] pieces with a frame
/// between them. Reading stops at the end of the file, at [maxBytes], or
/// when the parser's segment cap is reached; the last two show the layers
/// read so far, marked as cut short.
///
/// The layer starts at the top one, so the whole print shows from above,
/// and the layer and the travels flag last as long as the controller.
class GcodeViewerController extends ChangeNotifier with SafeNotifier {
  GcodeViewerController({
    required this.path,
    this.serial,
    this.readRange = CodeViewerService.readRange,
    this.limits = GcodeViewerConfig.limits,
    this.chunkBytes = GcodeViewerConfig.chunkBytes,
    this.sliceBytes = GcodeViewerConfig.sliceBytes,
    this.maxBytes = GcodeViewerConfig.maxBytes,
    this.yieldToUi = _yieldToUi,
  });

  /// The file's files-relative path.
  final String path;

  /// The device the file is on, null for the internal drive.
  final String? serial;

  final ReadCodeRangeFn readRange;

  /// The caps the parser holds the file to.
  final QuarkGcodeLimits limits;

  /// How much one ranged read asks for.
  final int chunkBytes;

  /// How much is parsed between two frames.
  final int sliceBytes;

  /// The most of the file read.
  final int maxBytes;

  final YieldToUiFn yieldToUi;

  QuarkGcodeToolpath? _toolpath;
  bool _isLoading = true;
  Object? _error;
  int? _fileSize;
  int _bytesRead = 0;
  int _layer = 0;
  bool _showTravels = false;
  int _generation = 0;

  /// The toolpath, once read.
  QuarkGcodeToolpath? get toolpath => _toolpath;

  /// Whether the file is still being read.
  bool get isLoading => _isLoading;

  /// What the request failed with, null once it has worked. The page turns
  /// it into a sentence.
  Object? get error => _error;

  /// The file's size in bytes, null until the Quark says.
  int? get fileSize => _fileSize;

  /// How much of what will be read has been, from 0 to 1, or null while the
  /// file's size is unknown.
  double? get progress {
    final size = _fileSize;
    if (size == null || size == 0) return null;
    return _bytesRead / math.min(size, maxBytes);
  }

  /// The index of the layer showing, from 0 at the bottom.
  int get layer => _layer;

  /// Whether the layer's travel moves show.
  bool get showTravels => _showTravels;

  /// Reads and parses the file, dropping what was read before.
  Future<void> load() async {
    final generation = ++_generation;
    _isLoading = true;
    _error = null;
    _bytesRead = 0;
    notifyListeners();
    try {
      final parser = QuarkGcodeParser(limits: limits);
      var offset = 0;
      var atEnd = false;
      while (offset < maxBytes && !parser.isFull) {
        final length = math.min(chunkBytes, maxBytes - offset);
        final page = await readRange(
          path,
          start: offset,
          length: length,
          serial: serial,
        );
        if (generation != _generation) return;
        _fileSize ??= page.totalSize;
        final bytes = page.bytes;
        for (var start = 0; start < bytes.length; start += sliceBytes) {
          if (start > 0) {
            await yieldToUi();
            if (generation != _generation) return;
          }
          parser.add(
            Uint8List.sublistView(
              bytes,
              start,
              math.min(start + sliceBytes, bytes.length),
            ),
          );
          if (parser.isFull) break;
        }
        offset += bytes.length;
        _bytesRead = offset;
        // A short read is the end of the file, whatever size was reported.
        if (bytes.length < length) {
          atEnd = true;
          break;
        }
        final size = _fileSize;
        if (size != null && offset >= size) {
          atEnd = true;
          break;
        }
        notifyListeners();
        await yieldToUi();
        if (generation != _generation) return;
      }
      final toolpath = parser.finish(truncated: !atEnd);
      _toolpath = toolpath;
      _layer = math.max(0, toolpath.layers.length - 1);
    } catch (e) {
      if (generation != _generation) return;
      _error = e;
    }
    _isLoading = false;
    notifyListeners();
  }

  /// Shows the layer at [layer], clamped to the toolpath's.
  void setLayer(int layer) {
    final count = _toolpath?.layers.length ?? 0;
    final next = count == 0 ? 0 : layer.clamp(0, count - 1);
    if (next == _layer) return;
    _layer = next;
    notifyListeners();
  }

  /// Shows the travel moves, or hides them.
  void setShowTravels(bool show) {
    if (_showTravels == show) return;
    _showTravels = show;
    notifyListeners();
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }
}
