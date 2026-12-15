// cspell:ignore nexttrack previoustrack seekto
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:quark/models/music_track.dart';
import 'package:quark/services/media_session.dart';
import 'package:web/web.dart' as web;

/// The web's [MediaSession]: the browser's Media Session API, or nothing in
/// a browser without one.
MediaSession createMediaSession() => BrowserMediaSession();

/// The `seekTime` the browser passes with a `seekto` action, in seconds.
extension type SeekActionDetails(JSObject _) implements JSObject {
  /// Where to seek to, in seconds.
  external double? get seekTime;
}

/// A [MediaSession] over `navigator.mediaSession`, which hands the browser
/// the track for its media hub and the OS's now-playing controls, and takes
/// back hardware media keys and those controls' presses.
///
/// The player reports on every tick, so this writes to the browser only what
/// changed: the metadata when the track does, the playback state when play
/// or pause does, and the position when it jumps from where the browser
/// would put it on its own.
class BrowserMediaSession implements MediaSession {
  /// A jump bigger than this, from where the position should be by now, is a
  /// seek the browser has to be told about.
  static const _drift = Duration(milliseconds: 1500);

  web.MediaSession? get _session => web.window.navigator.has('mediaSession')
      ? web.window.navigator.mediaSession
      : null;

  MusicTrack? _track;
  bool? _playing;
  Duration? _duration;
  Duration _position = Duration.zero;
  DateTime _positionAt = DateTime.now();

  @override
  void bind(MediaSessionActions actions) {
    final session = _session;
    if (session == null) return;
    void handle(String action, void Function(JSObject? details) handler) {
      try {
        session.setActionHandler(action, handler.toJS);
      } catch (_) {
        // A browser that does not know an action throws rather than ignore it.
      }
    }

    handle('play', (_) => actions.play());
    handle('pause', (_) => actions.pause());
    handle('nexttrack', (_) => actions.next());
    handle('previoustrack', (_) => actions.previous());
    handle('seekto', (details) {
      final seconds = details == null
          ? null
          : SeekActionDetails(details).seekTime;
      if (seconds == null) return;
      actions.seekTo(Duration(milliseconds: (seconds * 1000).round()));
    });
  }

  @override
  void update({
    required MusicTrack track,
    required bool playing,
    required Duration position,
    required Duration duration,
  }) {
    final session = _session;
    if (session == null) return;
    final now = DateTime.now();
    var moved = false;
    if (!identical(track, _track)) {
      _track = track;
      session.metadata = web.MediaMetadata(
        web.MediaMetadataInit(
          title: track.title,
          artist: track.artist,
          album: track.album,
        ),
      );
      moved = true;
    }
    if (playing != _playing) {
      _playing = playing;
      session.playbackState = playing ? 'playing' : 'paused';
      moved = true;
    }
    if (duration != _duration) {
      _duration = duration;
      moved = true;
    }
    final expected = playing
        ? _position + now.difference(_positionAt)
        : _position;
    if ((position - expected).abs() > _drift) moved = true;
    if (!moved) return;
    _position = position;
    _positionAt = now;
    if (duration <= Duration.zero) return;
    try {
      session.setPositionState(
        web.MediaPositionState(
          duration: duration.inMilliseconds / 1000,
          playbackRate: 1,
          position:
              (position > duration ? duration : position).inMilliseconds / 1000,
        ),
      );
    } catch (_) {
      // A browser that rejects the state keeps showing the one before.
    }
  }

  @override
  void clear() {
    final session = _session;
    _track = null;
    _playing = null;
    _duration = null;
    if (session == null) return;
    session.metadata = null;
    session.playbackState = 'none';
  }
}
