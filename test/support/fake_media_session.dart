import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/media_session.dart';

/// Records what a player or coordinator tells the system's now-playing session.
class FakeMediaSession implements MediaSession {
  /// Last bound system action handlers, or null before [bind].
  MediaSessionActions? actions;

  /// Currently published item, or null before [update] or after [clear].
  MediaSessionItem? item;

  /// Whether the published item is playing.
  bool playing = false;

  /// Whether [clear] was the most recent state change.
  bool cleared = false;

  /// Whether skip-forward and skip-backward controls are offered.
  bool skips = false;

  /// Playback speed from the most recent [update].
  double speed = 1;

  /// Number of calls to [update].
  int updates = 0;

  @override
  void bind(MediaSessionActions actions) => this.actions = actions;

  @override
  void update({
    required MediaSessionItem item,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  }) {
    this.item = item;
    this.speed = speed;
    this.skips = skips;
    this.playing = playing;
    cleared = false;
    updates++;
  }

  @override
  void clear() {
    item = null;
    playing = false;
    cleared = true;
  }
}
