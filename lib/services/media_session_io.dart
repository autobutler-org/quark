// cspell:ignore MPRIS
import 'package:quark/models/music_track.dart';
import 'package:quark/services/media_session.dart';

/// A native build's [MediaSession], which does nothing yet: the Android and
/// iOS lock screens and Linux MPRIS wait on the playback engine decision
/// (#2997).
MediaSession createMediaSession() => NativeMediaSession();

/// A [MediaSession] with no system session behind it.
class NativeMediaSession implements MediaSession {
  @override
  void bind(MediaSessionActions actions) {}

  @override
  void update({
    required MusicTrack track,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  }) {}

  @override
  void clear() {}
}
