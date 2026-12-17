import 'package:flutter/foundation.dart';
import 'package:quark/services/music_engine_io.dart'
    if (dart.library.js_interop) 'package:quark/services/music_engine_web.dart';
import 'package:quark_widgets/quark_widgets.dart' show EqualizerSettings;

/// Where a [MusicEngine] is in its track.
@immutable
class MusicEngineState {
  /// A state; the default is nothing loaded.
  const MusicEngineState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.playing = false,
    this.completed = false,
    this.speed = 1,
  });

  /// How far into the track playback is.
  final Duration position;

  /// How long the track is; zero while it is unknown.
  final Duration duration;

  /// Whether it is playing.
  final bool playing;

  /// Whether it has played to its end.
  final bool completed;

  /// How fast it plays: 1 is normal speed.
  final double speed;

  @override
  bool operator ==(Object other) =>
      other is MusicEngineState &&
      other.position == position &&
      other.duration == duration &&
      other.playing == playing &&
      other.completed == completed &&
      other.speed == speed;

  @override
  int get hashCode =>
      Object.hash(position, duration, playing, completed, speed);
}

/// A track a [MusicEngine] could not load. [userMessage] is the reason when
/// it is one a user can act on (the Quark refused the file, say); otherwise
/// the caller says the format is not supported.
class MusicLoadException implements Exception {
  /// A failed load, with a reason for the user or none.
  const MusicLoadException([this.userMessage]);

  /// Why the track could not load, ready for a user to read, or null.
  final String? userMessage;

  @override
  String toString() => 'MusicLoadException(${userMessage ?? 'unsupported'})';
}

/// The music player's audio engine (#4766): what turns a track's URL into
/// sound, apart from every video player in the app.
///
/// `MusicPlayerController` holds one for its whole life and loads each
/// track into it, so an engine can keep state across tracks: an audio
/// filter chain, an audio session, the next track for gapless playback
/// ([setNext]).
/// [value] says where it is and notifies on every change.
///
/// Native builds use `MediaKitMusicEngine`, libmpv through `media_kit`. The
/// web uses `WebMusicEngine`, an audio element of its own, behind a Web
/// Audio graph while the equalizer is in use ([setEqualizer]).
abstract class MusicEngine implements ValueListenable<MusicEngineState> {
  /// The engine for this platform, made by [create].
  factory MusicEngine() => create();

  /// Makes the engine for this platform. A test, where neither libmpv nor
  /// a browser is there, swaps in a fake.
  @visibleForTesting
  static MusicEngine Function() create = createMusicEngine;

  /// Loads [source] in place of whatever was loaded, paused at its start,
  /// and completes once it can play. A track that cannot load throws a
  /// [MusicLoadException]. A load overtaken by another, or by [unload],
  /// completes without error and leaves the later one in place.
  Future<void> load(Uri source);

  /// Queues [source] to play straight after the loaded track, in place of
  /// whatever was queued; null queues nothing (#4804). Loading a track, or
  /// unloading, drops it.
  ///
  /// At the end of the loaded track the engine moves on to it by itself,
  /// fires [advanced] and then reports it in [value], as if it had been
  /// loaded and played. Native builds play it without a gap. The web only
  /// buffers it ahead and starts it when the track before ends, which is
  /// quicker than loading it then but still leaves a short gap. A queued
  /// track that cannot start is dropped, and the loaded one completes as
  /// it would with nothing queued, so the caller loads it and hears why.
  Future<void> setNext(Uri? source);

  /// Fires each time the engine has moved on by itself to the track
  /// [setNext] queued, before [value] describes it.
  Stream<void> get advanced;

  /// Stops and lets go of the loaded track.
  Future<void> unload();

  /// Plays the loaded track. Throws if the platform refuses to start it.
  Future<void> play();

  /// Pauses the loaded track.
  Future<void> pause();

  /// Moves playback to [position].
  Future<void> seekTo(Duration position);

  /// Plays at [speed] times normal speed.
  Future<void> setSpeed(double speed);

  /// Sets the loudness from 0, silent, to 1, the track as it is.
  Future<void> setVolume(double volume);

  /// Applies [settings] to this and every later track (#4766), with
  /// [EqualizerSettings.appliedPreampDb] on top of [setVolume]'s loudness,
  /// so the equalizer never makes a track louder than it was made. The web
  /// also puts a limiter after it; native builds have none yet, because the
  /// libmpv builds they ship carry no limiter filter.
  Future<void> setEqualizer(EqualizerSettings settings);

  /// Lets go of everything it holds. It cannot be used afterwards.
  void dispose();
}
