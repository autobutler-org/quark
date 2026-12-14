import 'package:flutter/foundation.dart';
import 'package:quark/services/music_service.dart';

/// Sends the Quark what the audio player is playing (#4720), so a photo frame
/// signed in as this account can show it.
///
/// The player calls [update] whenever its state changes. A report goes out
/// when playback starts or pauses, when the position jumps (a seek), and every
/// [heartbeat] while it plays; the Quark moves the position on by itself in
/// between, and drops a playing track it has not heard about for two minutes.
/// [switchTo] moves it on to the next track in the play queue (#2983), which
/// is reported as soon as the player says what it is doing; the report is
/// replaced, never cleared, between tracks, so a photo frame showing it goes
/// straight from one to the next. [stop] clears it when the player closes.
/// Reports are best effort: one that fails is logged and the next one tries
/// again.
class NowPlayingReporter {
  /// Reports for the file at [relPath] on drive [serial], null for the
  /// internal one.
  NowPlayingReporter({
    required String? serial,
    required String relPath,
    this.heartbeat = const Duration(seconds: 15),
    DateTime Function()? now,
    Future<void> Function({
      required String? serial,
      required String relPath,
      required int positionMs,
      required int durationMs,
      required bool paused,
    })?
    report,
    Future<void> Function()? clear,
  }) : _serial = serial,
       _relPath = relPath,
       _now = now ?? DateTime.now,
       _report = report ?? MusicService.reportNowPlaying,
       _clear = clear ?? MusicService.clearNowPlaying;

  String? _serial;
  String _relPath;

  /// The drive holding the file, null for the internal one.
  String? get serial => _serial;

  /// The file's path on its drive.
  String get relPath => _relPath;

  /// How often a report goes out while the track plays.
  final Duration heartbeat;

  final DateTime Function() _now;
  final Future<void> Function({
    required String? serial,
    required String relPath,
    required int positionMs,
    required int durationMs,
    required bool paused,
  })
  _report;
  final Future<void> Function() _clear;

  /// A position this far from where the last report says playback should be
  /// is a seek, and goes out at once.
  static const _jump = Duration(seconds: 3);

  DateTime? _sentAt;
  Duration _sentPosition = Duration.zero;
  bool _sentPlaying = false;
  bool _stopped = false;

  /// Takes the player's state, and reports it when the Quark's picture of it
  /// would otherwise be wrong or stale.
  void update({
    required Duration position,
    required Duration duration,
    required bool playing,
  }) {
    if (_stopped) return;
    final now = _now();
    final sentAt = _sentAt;
    if (sentAt != null && playing == _sentPlaying) {
      final since = now.difference(sentAt);
      final expected = _sentPlaying ? _sentPosition + since : _sentPosition;
      final drift = (position - expected).abs();
      if (drift < _jump && (!playing || since < heartbeat)) return;
    }
    _sentAt = now;
    _sentPosition = position;
    _sentPlaying = playing;
    _report(
      serial: serial,
      relPath: relPath,
      positionMs: position.inMilliseconds,
      durationMs: duration.inMilliseconds,
      paused: !playing,
    ).catchError((Object e) {
      debugPrint('[now_playing_reporter.dart] report failed: $e');
    });
  }

  /// Reports the file at [relPath] on drive [serial] from the next [update]
  /// on, whatever the last report said.
  void switchTo({required String? serial, required String relPath}) {
    _serial = serial;
    _relPath = relPath;
    _sentAt = null;
  }

  /// Tells the Quark the player closed. Later [update]s are ignored.
  Future<void> stop() async {
    if (_stopped) return;
    _stopped = true;
    if (_sentAt == null) return;
    try {
      await _clear();
    } catch (e) {
      debugPrint('[now_playing_reporter.dart] clear failed: $e');
    }
  }
}
