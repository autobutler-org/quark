import 'package:flutter/foundation.dart';
import 'package:quark/services/music_service.dart';

/// Records a track play (#3284) once per play when playback crosses its
/// threshold: 30 seconds, or half of the track's duration when the track is
/// shorter than 60 seconds.
///
/// The player calls [update] as playback progresses, [switchTo] when moving
/// to another track in place, [reset] when replaying the same track on repeat,
/// and [stop] when closing. Reports are best effort: errors are logged without
/// interrupting playback.
class PlayHistoryReporter {
  /// Creates a reporter for [relPath] on drive [serial] (null for the internal
  /// drive). Tests may inject a custom [record] callback.
  PlayHistoryReporter({
    required String? serial,
    required String relPath,
    Future<void> Function({required String? serial, required String relPath})?
    record,
  }) : _serial = serial,
       _relPath = relPath,
       _record = record ?? MusicService.recordPlay;

  /// Play threshold for tracks of 60 seconds or more, or unknown duration.
  static const Duration defaultThreshold = Duration(seconds: 30);

  /// Tracks shorter than this use half their duration as the threshold.
  static const Duration shortTrackCutoff = Duration(seconds: 60);

  /// Computes the play threshold for a track of [duration].
  static Duration thresholdFor(Duration duration) {
    if (duration <= Duration.zero || duration >= shortTrackCutoff) {
      return defaultThreshold;
    }
    return duration ~/ 2;
  }

  String? _serial;
  String _relPath;
  final Future<void> Function({
    required String? serial,
    required String relPath,
  })
  _record;

  bool _recorded = false;
  bool _hasPlayed = false;
  bool _stopped = false;

  /// Checks whether playback has crossed the play threshold and posts the play
  /// at most once per play.
  void update({
    required Duration position,
    required Duration duration,
    required bool playing,
    bool completed = false,
  }) {
    if (_stopped || _recorded) return;
    if (playing) {
      _hasPlayed = true;
    }
    if (!playing && !(completed && _hasPlayed)) return;
    final threshold = thresholdFor(duration);
    if (position >= threshold && (position > Duration.zero || completed)) {
      _recorded = true;
      _record(serial: _serial, relPath: _relPath).catchError((Object e) {
        debugPrint('[play_history_reporter.dart] record failed: $e');
      });
    }
  }

  /// Switches reporting to [relPath] on [serial] and clears per-play state.
  void switchTo({required String? serial, required String relPath}) {
    _serial = serial;
    _relPath = relPath;
    _recorded = false;
    _hasPlayed = false;
  }

  /// Resets the current track's play gate so a repeat-one replay can record a
  /// new play.
  void reset() {
    _recorded = false;
    _hasPlayed = false;
  }

  /// Stops reporting for this player session. Later [update] calls are ignored.
  void stop() {
    _stopped = true;
  }
}
