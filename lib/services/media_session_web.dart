// cspell:ignore nexttrack previoustrack seekto seekbackward seekforward
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/media_session_report.dart';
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
/// a [MediaSessionReporter] says changed: the metadata when the track does,
/// the playback state when play or pause does, and the position when the
/// browser's would be wrong.
class BrowserMediaSession implements MediaSession {
  web.MediaSession? get _session => web.window.navigator.has('mediaSession')
      ? web.window.navigator.mediaSession
      : null;

  final _reporter = MediaSessionReporter();
  MediaSessionActions? _actions;

  /// Sets [action]'s handler, or clears it when [handler] is null, so the
  /// browser stops offering the control.
  void _handle(String action, void Function(JSObject? details)? handler) {
    try {
      _session?.setActionHandler(action, handler?.toJS);
    } catch (_) {
      // A browser that does not know an action throws rather than ignore it.
    }
  }

  @override
  void bind(MediaSessionActions actions) {
    _actions = actions;
    _handle('play', (_) => actions.play());
    _handle('pause', (_) => actions.pause());
    _handle('nexttrack', (_) => actions.next());
    _handle('previoustrack', (_) => actions.previous());
    _handle('seekto', (details) {
      final seconds = details == null
          ? null
          : SeekActionDetails(details).seekTime;
      if (seconds == null) return;
      actions.seekTo(Duration(milliseconds: (seconds * 1000).round()));
    });
  }

  @override
  void update({
    required MediaSessionItem item,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  }) {
    final session = _session;
    if (session == null) return;
    final change = _reporter.take(
      item: item,
      playing: playing,
      position: position,
      duration: duration,
      speed: speed,
      skips: skips,
    );
    final actions = _actions;
    if (change.skips && actions != null) {
      _handle('seekbackward', skips ? (_) => actions.seekBackward() : null);
      _handle('seekforward', skips ? (_) => actions.seekForward() : null);
    }
    if (change.track) {
      session.metadata = web.MediaMetadata(
        web.MediaMetadataInit(
          title: item.title,
          artist: item.artist,
          album: item.album,
        ),
      );
    }
    if (change.playing) {
      session.playbackState = playing ? 'playing' : 'paused';
    }
    if (!change.moved || duration <= Duration.zero) return;
    try {
      session.setPositionState(
        web.MediaPositionState(
          duration: duration.inMilliseconds / 1000,
          playbackRate: speed,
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
    _reporter.reset();
    _handle('seekbackward', null);
    _handle('seekforward', null);
    if (session == null) return;
    session.metadata = null;
    session.playbackState = 'none';
  }
}
