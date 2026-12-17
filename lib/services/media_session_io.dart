// cspell:ignore MPRIS
import 'dart:async';
import 'dart:io' show Platform;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/media_session_report.dart';
import 'package:quark/services/music_audio_handler.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';

/// A native build's [MediaSession]: the system's own media controls, through
/// `audio_service`.
MediaSession createMediaSession() => NativeMediaSession();

/// A [MediaSession] over `audio_service` (#4802), which shows the track and
/// its controls where the system shows them: on Android, the media
/// notification, the lock screen and a media foreground service that keeps
/// the app playing in the background; on iOS, the lock screen and Control
/// Center; on Linux, MPRIS over D-Bus, which the desktop's media controls
/// and media keys read.
///
/// The system session starts the first time something plays, not when the app
/// starts. Where it cannot start (a Linux desktop with no session bus, say),
/// this does nothing and the player plays on.
///
/// The player reports on every tick, so this passes on only what a
/// [MediaSessionReporter] says changed: the track when it changes, and the
/// playback state when play or pause, the controls, or the position the
/// system would work out by itself do.
class NativeMediaSession implements MediaSession {
  /// Starts the system session with [register] (`audio_service` by default)
  /// and finds a track's cover with [coverOf] (from the Quark's thumbnails by
  /// default). A test passes fakes for both, and [now] for the clock.
  NativeMediaSession({
    Future<void> Function(MusicAudioHandler handler)? register,
    Future<Uri?> Function(MusicTrack track)? coverOf,
    DateTime Function()? now,
  }) : _register = register ?? registerWithSystem,
       _coverOf = coverOf ?? coverFile,
       _reporter = MediaSessionReporter(now: now);

  final Future<void> Function(MusicAudioHandler handler) _register;
  final Future<Uri?> Function(MusicTrack track) _coverOf;
  final MediaSessionReporter _reporter;

  /// What the system talks to.
  @visibleForTesting
  final handler = MusicAudioHandler();

  Future<void>? _registered;
  MusicTrack? _track;
  Uri? _cover;

  @override
  void bind(MediaSessionActions actions) => handler.actions = actions;

  @override
  void update({
    required MusicTrack track,
    required bool playing,
    required Duration position,
    required Duration duration,
    double speed = 1,
    bool skips = false,
  }) {
    _registered ??= _register(handler).catchError((Object error) {
      debugPrint('The system media controls did not start: $error');
    });
    final change = _reporter.take(
      track: track,
      playing: playing,
      position: position,
      duration: duration,
      speed: speed,
      skips: skips,
    );
    if (change.track) {
      _track = track;
      _cover = null;
      if (track.hasCover) unawaited(_findCover(track));
    }
    if (change.track || change.duration) _showTrack(duration);
    if (!change.any) return;
    handler.playbackState.add(
      PlaybackState(
        controls: [
          MediaControl.skipToPrevious,
          if (skips) MediaControl.rewind,
          playing ? MediaControl.pause : MediaControl.play,
          if (skips) MediaControl.fastForward,
          MediaControl.skipToNext,
        ],
        systemActions: const {MediaAction.seek},
        androidCompactActionIndices: skips ? const [1, 2, 3] : const [0, 1, 2],
        processingState: AudioProcessingState.ready,
        playing: playing,
        updatePosition: duration > Duration.zero && position > duration
            ? duration
            : position,
        speed: speed,
      ),
    );
  }

  /// Shows the loaded track, [duration] long, zero while it is unknown.
  void _showTrack(Duration duration) {
    final track = _track;
    if (track == null) return;
    final known = duration > Duration.zero
        ? duration
        : Duration(milliseconds: track.durationMs);
    handler.mediaItem.add(
      MediaItem(
        id: '${track.serial}:${track.relPath}',
        title: track.title,
        artist: track.artist.isEmpty ? null : track.artist,
        album: track.album.isEmpty ? null : track.album,
        genre: track.genre.isEmpty ? null : track.genre,
        duration: known > Duration.zero ? known : null,
        artUri: _cover,
      ),
    );
  }

  /// Adds [track]'s cover once it is found, if [track] is still the one
  /// loaded.
  Future<void> _findCover(MusicTrack track) async {
    Uri? cover;
    try {
      cover = await _coverOf(track);
    } catch (_) {
      // No cover: the system shows the track without one.
    }
    if (cover == null || !identical(track, _track)) return;
    _cover = cover;
    _showTrack(handler.mediaItem.value?.duration ?? Duration.zero);
  }

  @override
  void clear() {
    _reporter.reset();
    _track = null;
    _cover = null;
    if (_registered == null) return;
    handler.mediaItem.add(null);
    handler.playbackState.add(PlaybackState());
  }

  /// Starts `audio_service` with [handler], once for the app.
  static Future<void> registerWithSystem(MusicAudioHandler handler) =>
      _system ??= AudioService.init(
        builder: () => handler,
        // The cover is already a file from this store, so audio_service
        // downloads nothing; passing it keeps a second store from opening.
        cacheManager: ThumbnailCacheManager.instance,
        config: AudioServiceConfig(
          // Also MPRIS's bus name on Linux, and its channel name the name a
          // Linux desktop shows for the player.
          androidNotificationChannelId: 'org.autobutler.quark.music',
          androidNotificationChannelName: Platform.isLinux ? 'Quark' : 'Music',
          androidNotificationIcon: 'drawable/audio_service_play_arrow',
          rewindInterval: handler.actions?.seekBackwardBy ?? _defaultSkip,
          fastForwardInterval: handler.actions?.seekForwardBy ?? _defaultSkip,
        ),
      );

  static Future<void>? _system;
  static const _defaultSkip = Duration(seconds: 10);

  /// [track]'s cover as a file in the thumbnail cache, for the system to
  /// show; null for a track without one.
  static Future<Uri?> coverFile(MusicTrack track) async {
    if (!track.hasCover || track.relPath.isEmpty) return null;
    final url = FilesService.constructThumbnailUrl(
      track.relPath,
      serial: track.serial.isEmpty ? null : track.serial,
    );
    final file = await ThumbnailCacheManager.instance.getSingleFile(
      url.toString(),
      key: ThumbnailCacheManager.keyFor(url),
    );
    return file.uri;
  }
}
