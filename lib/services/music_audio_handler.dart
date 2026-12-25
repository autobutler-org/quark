// cspell:ignore MPRIS
import 'package:audio_service/audio_service.dart';
import 'package:quark/services/media_session.dart';

/// Whatever is playing as `audio_service` sees it (#4802): what the Android
/// notification and lock screen, the iOS lock screen and Control Center, a
/// headset's buttons and Linux's MPRIS send land here and go on to the
/// [MediaSessionActions] of whoever holds the system's controls, the music
/// player or a book being read aloud (#5429).
///
/// It plays nothing itself. The player plays through its own engine and
/// reports what it is doing to `NativeMediaSession`, which shows it to the
/// system through this handler's `mediaItem` and `playbackState`.
class MusicAudioHandler extends BaseAudioHandler {
  /// The actions of whoever holds the controls, set once it binds; until then
  /// the system's presses do nothing.
  MediaSessionActions? actions;

  @override
  Future<void> play() async => actions?.play();

  @override
  Future<void> pause() async => actions?.pause();

  @override
  Future<void> skipToNext() async => actions?.next();

  @override
  Future<void> skipToPrevious() async => actions?.previous();

  @override
  Future<void> seek(Duration position) async => actions?.seekTo(position);

  @override
  Future<void> rewind() async => actions?.seekBackward();

  @override
  Future<void> fastForward() async => actions?.seekForward();

  /// Pauses and takes the notification down: the notification swiped away
  /// while paused, or the system asking the player to stop.
  @override
  Future<void> stop() async {
    actions?.pause();
    await super.stop();
  }

  /// The app swiped out of the recent apps on Android: music that is playing
  /// goes on, and paused music lets the app go. The same holds for a book
  /// being read aloud.
  @override
  Future<void> onTaskRemoved() async {
    if (!playbackState.value.playing) await stop();
  }
}
