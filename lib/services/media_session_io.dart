// cspell:ignore MPRIS
import 'dart:async';
import 'dart:io' show Platform;

import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/media_session_report.dart';
import 'package:quark/services/music_audio_handler.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';

/// A native build's [MediaSession]: the system's own media controls, through
/// `audio_service`.
MediaSession createMediaSession() => NativeMediaSession();

/// A [MediaSession] over `audio_service` (#4802), which shows what is playing
/// and its controls where the system shows them: on Android, the media
/// notification, the lock screen and a media foreground service that keeps
/// the app playing in the background; on iOS, the lock screen and Control
/// Center; on macOS, Control Center and the media keys; on Linux, MPRIS over
/// D-Bus, which the desktop's media controls and media keys read. `audio_service` has nothing for Windows, where this
/// shows no controls (#5678).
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
  /// and finds an item's cover with [coverOf] (from the Quark's thumbnails by
  /// default). A test passes fakes for both, and [now] for the clock.
  NativeMediaSession({
    Future<void> Function(MusicAudioHandler handler)? register,
    Future<Uri?> Function(MediaSessionItem item)? coverOf,
    DateTime Function()? now,
  }) : _register = register ?? registerWithSystem,
       _coverOf = coverOf ?? coverFile,
       _reporter = MediaSessionReporter(now: now);

  final Future<void> Function(MusicAudioHandler handler) _register;
  final Future<Uri?> Function(MediaSessionItem item) _coverOf;
  final MediaSessionReporter _reporter;

  /// What the system talks to.
  @visibleForTesting
  final handler = MusicAudioHandler();

  Future<void>? _registered;
  MediaSessionItem? _item;
  Uri? _cover;

  @override
  void bind(MediaSessionActions actions) => handler.actions = actions;

  @override
  void update({
    required MediaSessionItem item,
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
      item: item,
      playing: playing,
      position: position,
      duration: duration,
      speed: speed,
      skips: skips,
    );
    if (change.track) {
      _item = item;
      _cover = null;
      if (item.coverPath.isNotEmpty) unawaited(_findCover(item));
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

  /// Shows the loaded item, [duration] long, zero while it is unknown.
  void _showTrack(Duration duration) {
    final item = _item;
    if (item == null) return;
    final known = duration > Duration.zero ? duration : item.duration;
    handler.mediaItem.add(
      MediaItem(
        id: item.id,
        title: item.title,
        artist: item.artist.isEmpty ? null : item.artist,
        album: item.album.isEmpty ? null : item.album,
        genre: item.genre.isEmpty ? null : item.genre,
        duration: known > Duration.zero ? known : null,
        artUri: _cover,
      ),
    );
  }

  /// Adds [item]'s cover once it is found, if [item] is still the one
  /// loaded.
  Future<void> _findCover(MediaSessionItem item) async {
    Uri? cover;
    try {
      cover = await _coverOf(item);
    } catch (_) {
      // No cover: the system shows the item without one.
    }
    if (cover == null || item != _item) return;
    _cover = cover;
    _showTrack(handler.mediaItem.value?.duration ?? Duration.zero);
  }

  @override
  void clear() {
    _reporter.reset();
    _item = null;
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

  /// [item]'s cover as a file in the thumbnail cache, for the system to
  /// show; null for an item without one.
  static Future<Uri?> coverFile(MediaSessionItem item) async {
    if (item.coverPath.isEmpty) return null;
    final url = FilesService.constructThumbnailUrl(
      item.coverPath,
      serial: item.coverSerial.isEmpty ? null : item.coverSerial,
    );
    final file = await ThumbnailCacheManager.instance.getSingleFile(
      url.toString(),
      key: ThumbnailCacheManager.keyFor(url),
    );
    return file.uri;
  }
}
