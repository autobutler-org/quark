import 'package:flutter/foundation.dart';
import 'package:quark/services/audio_peaks_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Reads the peaks the Quark keeps for a file; see [AudioPeaksService.fetch].
typedef FetchPeaks =
    Future<Uint8List?> Function(String relPath, {String? serial});

/// Measures a file's peaks; see [AudioPeaksService.measure].
typedef MeasurePeaks =
    Future<Uint8List?> Function(
      String relPath, {
      String? serial,
      bool Function()? canceled,
    });

/// Keeps measured peaks on the Quark; see [AudioPeaksService.upload].
typedef UploadPeaks =
    Future<void> Function(String relPath, Uint8List peaks, {String? serial});

/// The waveform of the recording the audio player is on (#4929), for the
/// player to draw in place of its plain progress bar.
///
/// [load] asks the Quark for the peaks kept for the file. When there are
/// none and the file is one this device can measure
/// ([AudioPeaksService.canMeasure]), it measures it as it downloads and gives the peaks to the Quark, so the
/// next open, on any device, reads them rather than measuring again. That
/// upload needs write access; a reader's measurement is shown but not kept.
///
/// Every failure leaves [peaks] null, and the player keeps its progress
/// bar: a missing waveform is never an error to show. Loading another file
/// abandons the one before, its download included.
class AudioWaveformController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller; the Quark's services unless a test passes its
  /// own.
  AudioWaveformController({
    FetchPeaks fetch = AudioPeaksService.fetch,
    MeasurePeaks measure = AudioPeaksService.measure,
    UploadPeaks upload = AudioPeaksService.upload,
    bool Function(String relPath) canMeasure = AudioPeaksService.canMeasure,
  }) : _fetch = fetch,
       _measure = measure,
       _upload = upload,
       _canMeasure = canMeasure;

  final FetchPeaks _fetch;
  final MeasurePeaks _measure;
  final UploadPeaks _upload;
  final bool Function(String relPath) _canMeasure;

  /// The waveform, each peak from 0 to 1 and the loudest at 1, or null
  /// while there is none.
  List<double>? get peaks => _peaks;
  List<double>? _peaks;

  /// Counts loads, so an abandoned one knows to stop.
  int _generation = 0;

  /// Shows the waveform of the file at [relPath] on [serial], in place of
  /// the last one's; an empty [relPath] shows none.
  Future<void> load(String relPath, {String? serial}) async {
    final generation = ++_generation;
    bool stale() => generation != _generation || isDisposed;
    if (_peaks != null) {
      _peaks = null;
      notifyListeners();
    }
    if (relPath.isEmpty) return;
    try {
      var bytes = await _fetch(relPath, serial: serial);
      if (bytes == null && _canMeasure(relPath) && !stale()) {
        bytes = await _measure(relPath, serial: serial, canceled: stale);
        if (bytes != null && !stale()) {
          _keep(relPath, bytes, serial);
        }
      }
      if (bytes == null || bytes.isEmpty || stale()) return;
      _peaks = scaled(bytes);
      notifyListeners();
    } catch (e) {
      debugPrint('waveform of $relPath: $e');
    }
  }

  /// Gives measured peaks to the Quark without holding up the waveform.
  void _keep(String relPath, Uint8List bytes, String? serial) {
    _upload(relPath, bytes, serial: serial).catchError((Object e) {
      debugPrint('could not keep the waveform of $relPath: $e');
    });
  }

  /// [bytes] as peaks from 0 to 1, scaled so the loudest is 1: a quiet
  /// recording still shows its shape.
  @visibleForTesting
  static List<double> scaled(Uint8List bytes) {
    final loudest = bytes.reduce((a, b) => a > b ? a : b);
    if (loudest == 0) return List.filled(bytes.length, 0);
    return [for (final b in bytes) b / loudest];
  }

  @override
  void dispose() {
    _generation++;
    super.dispose();
  }
}
