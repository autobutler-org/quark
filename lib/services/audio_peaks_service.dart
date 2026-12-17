import 'dart:typed_data';

import 'package:http/http.dart' show Request;
import 'package:quark/utils/error_text.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/wav_peaks.dart';

/// An audio file's waveform on the Quark (#4929): the peaks a client
/// measured, kept beside its thumbnails so a recording is measured once,
/// not on every open. The Quark decodes no audio (#2378), so the measuring
/// is done here, on the device playing it.
class AudioPeaksService {
  AudioPeaksService._();

  /// The largest file [measureWav] reads. Twenty minutes of CD-quality
  /// stereo; a voice memo is far smaller.
  static const int maxMeasuredBytes = 200 << 20;

  /// Whether [relPath] is a file [measureWav] can measure: a WAV, whose
  /// samples need no decoder. A compressed recording (`.m4a`, `.opus`) waits
  /// for an audio decoder (#2997).
  static bool canMeasure(String relPath) {
    final lower = relPath.toLowerCase();
    return lower.endsWith('.wav') || lower.endsWith('.wave');
  }

  /// The peaks kept for the audio file at [relPath], one byte each from 0
  /// (silence) to 255 (full scale), or null when nobody has measured it yet.
  ///
  /// api: GET /api/v0/thumbnails/{filePath}
  static Future<Uint8List?> fetch(String relPath, {String? serial}) async {
    final response = await FilesService.instance.authenticatedGet(
      FilesService.constructThumbnailUrl(
        relPath,
        serial: serial,
        size: 'peaks',
      ),
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ApiException(response.statusCode, 'Failed to load the waveform');
    }
    // The Quark keeps at most 1024 of them.
    return response.bodyBytes.isEmpty ? null : response.bodyBytes;
  }

  /// Measures the WAV at [relPath] as it downloads, never holding it whole
  /// ([WavPeaks]), or null when it is too large, is not a WAV this can read,
  /// or [canceled] says to stop.
  ///
  /// api: GET /api/v0/files/download
  static Future<Uint8List?> measureWav(
    String relPath, {
    String? serial,
    bool Function()? canceled,
  }) async {
    final response = await FilesService.instance.authenticatedSend(
      Request('GET', FilesService.downloadUrl(relPath, serial: serial)),
    );
    final length = response.contentLength;
    if (response.statusCode < 200 ||
        response.statusCode >= 300 ||
        (length != null && length > maxMeasuredBytes)) {
      // Let go of the body unread: it may be the whole file.
      await response.stream.listen(null).cancel();
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw ApiException(response.statusCode, 'Failed to read the recording');
      }
      return null;
    }
    var read = 0;
    return WavPeaks.measure(
      response.stream.map((chunk) {
        read += chunk.length;
        return chunk;
      }),
      length: length,
      canceled: () => read > maxMeasuredBytes || (canceled?.call() ?? false),
    );
  }

  /// Keeps [peaks] on the Quark for the audio file at [relPath]. Needs write
  /// access to the file; a reader's measurement stays on its device.
  ///
  /// api: PUT /api/v0/thumbnails/{filePath}
  static Future<void> upload(
    String relPath,
    Uint8List peaks, {
    String? serial,
  }) => FilesService.putThumbnail(path: relPath, serial: serial, peaks: peaks);
}
