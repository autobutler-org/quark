import 'dart:typed_data';

import 'package:http/http.dart' show Request;
import 'package:quark/utils/error_text.dart';
import 'package:quark/services/audio_decoder.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/wav_peaks.dart';

/// An audio file's waveform on the Quark (#4929): the peaks a client
/// measured, kept beside its thumbnails so a recording is measured once,
/// not on every open. The Quark decodes no audio (#2378), so the measuring
/// is done here, on the device playing it.
class AudioPeaksService {
  AudioPeaksService._();

  /// The largest WAV [measure] reads. Twenty minutes of CD-quality stereo; a
  /// voice memo is far smaller.
  static const int maxWavBytes = 200 << 20;

  /// The largest compressed recording [measure] reads: over an hour of a
  /// voice memo recorded in the app.
  static const int maxCompressedBytes = 32 << 20;

  /// Whether [relPath] is a file [measure] can measure: a WAV, whose samples
  /// need no decoder, or an `.m4a` or `.opus` where the platform [decodes]
  /// audio ([canDecodeAudio]).
  static bool canMeasure(String relPath, {bool? decodes}) =>
      _isWav(relPath) ||
      (_isCompressed(relPath) && (decodes ?? canDecodeAudio));

  static bool _isWav(String relPath) =>
      _hasExtension(relPath, const ['.wav', '.wave']);

  static bool _isCompressed(String relPath) =>
      _hasExtension(relPath, const ['.m4a', '.opus']);

  static bool _hasExtension(String relPath, List<String> extensions) =>
      extensions.any(relPath.toLowerCase().endsWith);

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

  /// Measures the recording at [relPath] as it downloads: a WAV by its
  /// samples ([WavPeaks]), anything else with the platform's decoder
  /// ([decodeAudioPeaks]). Null when it is too large, cannot be read, or
  /// [canceled] says to stop.
  ///
  /// api: GET /api/v0/files/download
  static Future<Uint8List?> measure(
    String relPath, {
    String? serial,
    bool Function()? canceled,
  }) async {
    final wav = _isWav(relPath);
    final maxBytes = wav ? maxWavBytes : maxCompressedBytes;
    final response = await FilesService.instance.authenticatedSend(
      Request('GET', FilesService.downloadUrl(relPath, serial: serial)),
    );
    final length = response.contentLength;
    final failed = response.statusCode < 200 || response.statusCode >= 300;
    if (failed || (length != null && length > maxBytes)) {
      // Let go of the body unread: it may be the whole file.
      await response.stream.listen(null).cancel();
      if (failed) {
        throw ApiException(response.statusCode, 'Failed to read the recording');
      }
      return null;
    }
    var read = 0;
    final bytes = response.stream.map((chunk) {
      read += chunk.length;
      return chunk;
    });
    bool stop() => read > maxBytes || (canceled?.call() ?? false);
    return wav
        ? WavPeaks.measure(bytes, length: length, canceled: stop)
        : decodeAudioPeaks(bytes, relPath, canceled: stop);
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
