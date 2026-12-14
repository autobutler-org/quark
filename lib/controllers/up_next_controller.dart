import 'package:flutter/foundation.dart';
import 'package:quark/models/up_next_episode.dart';
import 'package:quark/services/playback_position_service.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Reads the episode after a video; see [PlaybackPositionService.nextEpisode].
typedef LoadNextEpisode =
    Future<UpNextEpisode?> Function(String relPath, {String? serial});

/// What plays after one episode, and the countdown to it.
///
/// [load] asks the Quark for the next episode in the show. In the last
/// [countdown] of the video, [countdownLeft] says how long until it plays:
/// the time left in the video, so pausing pauses the countdown too. When it
/// reaches zero the page plays the next one, once ([claim]); [cancel] keeps
/// this video on screen instead. A video shorter than [minDuration] is not
/// treated as an episode, so a short clip never counts down from its start.
/// A failed load means no next episode: it never interrupts playback.
class UpNextController extends ChangeNotifier with SafeNotifier {
  /// Creates the controller for the video at [relPath] on [serial].
  UpNextController({
    required this.relPath,
    this.serial,
    LoadNextEpisode load = PlaybackPositionService.nextEpisode,
  }) : _load = load;

  /// How long before the end the up-next card shows and counts down.
  static const countdown = Duration(seconds: 10);

  /// The shortest video that counts down to a next episode.
  static const minDuration = Duration(minutes: 1);

  /// The video's files-relative path.
  final String relPath;

  /// The video's device; null is the internal drive.
  final String? serial;

  final LoadNextEpisode _load;

  /// The episode that follows; null when none does or it is not known yet.
  UpNextEpisode? get next => _next;
  UpNextEpisode? _next;

  /// Whether the user chose to stay on this video.
  bool get isCanceled => _canceled;
  bool _canceled = false;

  bool _claimed = false;

  /// Asks the Quark for the next episode.
  Future<void> load() async {
    try {
      _next = await _load(relPath, serial: serial);
    } catch (e) {
      debugPrint('UpNextController: no next episode for $relPath: $e');
      _next = null;
    }
    notifyListeners();
  }

  /// How long until the next episode plays at [position] of a video
  /// [duration] long; null while the card should not show: nothing follows,
  /// the user canceled, it already started, or it is not yet the last
  /// [countdown].
  Duration? countdownLeft(Duration position, Duration duration) {
    if (_next == null || _canceled || _claimed || duration < minDuration) {
      return null;
    }
    final left = duration - position;
    if (left > countdown) return null;
    return left.isNegative ? Duration.zero : left;
  }

  /// The next episode to play, once: null after the first call, after
  /// [cancel], or when nothing follows.
  UpNextEpisode? claim() {
    if (_next == null || _canceled || _claimed) return null;
    _claimed = true;
    notifyListeners();
    return _next;
  }

  /// Stays on this video: the card goes and nothing plays next.
  void cancel() {
    if (_canceled) return;
    _canceled = true;
    notifyListeners();
  }
}
