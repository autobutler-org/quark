// cspell:ignore MPRIS
import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/media_session_io.dart'
    if (dart.library.js_interop) 'package:quark/services/media_session_web.dart';

/// What a [MediaSession] calls when the user presses a system control: a
/// media key, the browser's media hub, a headset button, or the controls on a
/// phone's lock screen and notification.
class MediaSessionActions {
  /// Each action the player answers.
  const MediaSessionActions({
    required this.play,
    required this.pause,
    required this.next,
    required this.previous,
    required this.seekTo,
    required this.seekBackward,
    required this.seekForward,
    required this.seekBackwardBy,
    required this.seekForwardBy,
  });

  /// Plays the loaded track.
  final void Function() play;

  /// Pauses the loaded track.
  final void Function() pause;

  /// Moves on to the queue's next track.
  final void Function() next;

  /// Goes back to the track's start, or to the track before.
  final void Function() previous;

  /// Moves playback to a position in the loaded track.
  final void Function(Duration position) seekTo;

  /// Skips back in a long file, an audiobook's back 15 seconds (#4931).
  final void Function() seekBackward;

  /// Skips forward in a long file, an audiobook's forward 30 seconds.
  final void Function() seekForward;

  /// How far [seekBackward] goes, which the iOS lock screen shows on its
  /// button.
  final Duration seekBackwardBy;

  /// How far [seekForward] goes.
  final Duration seekForwardBy;
}

/// The system's now-playing session (#4768): it shows what is playing to the
/// operating system and routes the system's media controls back to whoever
/// plays it. The music player and a book being read aloud share the one the
/// system has, through `MediaSessionCoordinator` (#5429).
///
/// On the web it is the browser's Media Session API, which answers hardware
/// media keys and the browser's and the OS's media controls. In the native
/// builds it is `audio_service` (#4802): the Android notification and lock
/// screen, the iOS lock screen and Control Center, and Linux MPRIS.
abstract class MediaSession {
  /// The session for this platform.
  factory MediaSession() => createMediaSession();

  /// Routes the system's controls to [actions].
  void bind(MediaSessionActions actions);

  /// Shows [item] as now playing, [playing] or paused, [position] into an
  /// item [duration] long (zero while it is unknown), at [speed]. [skips]
  /// offers the system's seek-back and seek-forward controls, which only long
  /// audio has.
  void update({
    required MediaSessionItem item,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  });

  /// Says nothing is playing.
  void clear();
}
