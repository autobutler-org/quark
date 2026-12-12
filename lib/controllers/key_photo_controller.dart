import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/video_frames.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:video_player/video_player.dart';

/// Where the key photo picker stands.
enum KeyPhotoStatus {
  /// The motion is loading: the still shows, the strip is skeletons.
  loading,

  /// The motion is paused under the handle and can be scrubbed.
  ready,

  /// The chosen frame is being rendered and sent.
  saving,

  /// The motion could not be loaded, so no frame can be shown.
  unplayable,
}

/// Picks a Live Photo's key photo: the frame of its motion shown in place of
/// the camera's still (#4159).
///
/// It holds the paused motion the picker shows, moves it to the handle as a
/// finger drags, renders the strip's frames as they are asked for, and on
/// [save] renders the chosen frame and sends it to the Quark. Seeking keeps
/// one request in flight: the latest position wins and the ones between are
/// dropped, so the picture never queues stale frames.
///
/// Every outside call comes in through the constructor, so a test passes
/// fakes: [createPlayer] for the motion, [openFrames] for frame reading, and
/// [saveFrame] and [resetFrame] for the Quark.
class KeyPhotoController extends ChangeNotifier {
  /// Creates the picker for the photo at [relPath] on [serial], whose motion
  /// streams from [motionUrl] and whose key photo is [current], null while it
  /// shows the camera's still.
  KeyPhotoController({
    required this.relPath,
    required this.serial,
    required this.motionUrl,
    this.current,
    VideoPlayerController Function(Uri url)? createPlayer,
    Future<VideoFrames> Function(Uri url)? openFrames,
    Future<PhotoKeyFrame> Function(
      String relPath, {
      String? serial,
      required Duration offset,
      required Uint8List frame,
    })?
    saveFrame,
    Future<void> Function(String relPath, {String? serial})? resetFrame,
  }) : _createPlayer = createPlayer ?? VideoPlayerController.networkUrl,
       _openFrames = openFrames ?? openVideoFrames,
       _saveFrame = saveFrame ?? FilesService.savePhotoKeyFrame,
       _resetFrame = resetFrame ?? FilesService.resetPhotoKeyFrame,
       _position = current?.offset ?? Duration.zero;

  /// The photo's path on the Quark.
  final String relPath;

  /// The photo's drive, null for the internal one.
  final String? serial;

  /// Where the motion streams from.
  final Uri motionUrl;

  /// The key photo the photo had when the picker opened.
  final PhotoKeyFrame? current;

  final VideoPlayerController Function(Uri url) _createPlayer;
  final Future<VideoFrames> Function(Uri url) _openFrames;
  final Future<PhotoKeyFrame> Function(
    String relPath, {
    String? serial,
    required Duration offset,
    required Uint8List frame,
  })
  _saveFrame;
  final Future<void> Function(String relPath, {String? serial}) _resetFrame;

  VideoPlayerController? _player;
  VideoFrames? _frames;
  KeyPhotoStatus _status = KeyPhotoStatus.loading;
  Duration _duration = Duration.zero;
  Duration _position;
  bool _touched = false;
  Object? _error;
  bool _disposed = false;

  // The position the player is seeking to, and the one asked for since.
  Duration? _seeking;
  Duration? _pendingSeek;

  // The strip's frames, for the tile count they were asked for.
  int _tileCount = 0;
  final Map<int, Uint8List> _tiles = {};
  int _tileRun = 0;

  /// The paused motion to draw, once [status] is ready.
  VideoPlayerController? get player => _player;

  /// Where the picker stands.
  KeyPhotoStatus get status => _status;

  /// The clip's length.
  Duration get duration => _duration;

  /// How many frames the clip holds, at its frame rate.
  int get frameCount => math.max(
    1,
    (_duration.inMicroseconds *
            ImageViewerConfig.keyPhotoFrameRate /
            Duration.microsecondsPerSecond)
        .round(),
  );

  /// Where the handle is, on a whole frame.
  Duration get position => _position;

  /// Why the last save or reset failed, null when it did not.
  Object? get error => _error;

  /// Whether the handle is on a frame other than the current key photo, so
  /// there is something to save. With no key photo every frame is one.
  bool get canSave =>
      _status == KeyPhotoStatus.ready &&
      (current == null || _frameOf(_position) != _frameOf(current!.offset));

  /// Whether the person moved the handle off the key photo, which Cancel
  /// asks about before it throws away.
  bool get hasChanges => _touched && canSave;

  int _frameOf(Duration at) =>
      LiveFrameStrip.frameAt(at, _duration, frameCount);

  /// Loads the motion, paused, at the current key photo or the start.
  Future<void> load() async {
    final player = _createPlayer(motionUrl);
    _player = player;
    var playable = false;
    try {
      await player.setVolume(0);
      await player.initialize();
      playable = !player.value.hasError && !player.value.size.isEmpty;
    } catch (_) {
      // Left unplayable below.
    }
    if (_disposed) return;
    if (!playable) {
      _status = KeyPhotoStatus.unplayable;
      notifyListeners();
      return;
    }
    _duration = player.value.duration;
    _position = _snap(_position);
    _status = KeyPhotoStatus.ready;
    notifyListeners();
    _seek(_position);
  }

  Duration _snap(Duration at) =>
      LiveFrameStrip.timeOfFrame(_frameOf(at), _duration, frameCount);

  /// Moves the handle to [at], snapped to a frame, and the picture with it.
  void scrubTo(Duration at) {
    if (_status != KeyPhotoStatus.ready) return;
    final snapped = _snap(at);
    if (snapped == _position) return;
    _position = snapped;
    _touched = true;
    notifyListeners();
    _seek(snapped);
  }

  /// Moves the handle [delta] frames.
  void step(int delta) => scrubTo(
    LiveFrameStrip.timeOfFrame(
      (_frameOf(_position) + delta).clamp(0, frameCount - 1),
      _duration,
      frameCount,
    ),
  );

  void _seek(Duration at) {
    final player = _player;
    if (player == null) return;
    if (_seeking != null) {
      _pendingSeek = at;
      return;
    }
    _seeking = at;
    unawaited(
      player.seekTo(at).whenComplete(() {
        _seeking = null;
        final next = _pendingSeek;
        _pendingSeek = null;
        if (!_disposed && next != null && next != at) _seek(next);
      }),
    );
  }

  /// The strip's tile [index] of [count], or null while it is rendered. A
  /// new count starts the strip over.
  Uint8List? tile(int index, int count) {
    if (_status != KeyPhotoStatus.ready) return null;
    if (count != _tileCount) {
      _tileCount = count;
      _tiles.clear();
      final run = ++_tileRun;
      scheduleMicrotask(() => _renderTiles(count, run));
    }
    return _tiles[index];
  }

  Future<void> _renderTiles(int count, int run) async {
    final frames = await _framesOrNull();
    if (frames == null) return;
    for (var i = 0; i < count; i++) {
      if (_disposed || run != _tileRun) return;
      // The middle of each tile's stretch of the clip.
      final at = _duration * ((i + 0.5) / count);
      Uint8List? jpeg;
      try {
        jpeg = await frames.frameAt(
          at,
          longEdge: ImageViewerConfig.keyPhotoTileEdge,
        );
      } catch (_) {
        // A frame that will not render stays a skeleton.
      }
      if (_disposed || run != _tileRun || jpeg == null) continue;
      _tiles[i] = jpeg;
      notifyListeners();
    }
  }

  Future<VideoFrames?> _framesOrNull() async {
    try {
      return _frames ??= await _openFrames(motionUrl);
    } catch (_) {
      return null;
    }
  }

  /// Renders the frame under the handle and makes it the key photo. Returns
  /// the choice as the Quark recorded it, or null when it failed, with the
  /// reason in [error] and the handle where it was.
  Future<PhotoKeyFrame?> save() => _saving(() async {
    final frames = await _openFramesForSave();
    final jpeg = await frames.frameAt(
      _position,
      longEdge: ImageViewerConfig.keyPhotoFrameEdge,
    );
    if (jpeg == null) throw Exception('the frame at $_position did not render');
    return _saveFrame(relPath, serial: serial, offset: _position, frame: jpeg);
  });

  /// Puts the photo back to the camera's still. Returns whether it did,
  /// with the reason in [error] when it did not.
  Future<bool> resetToOriginal() async =>
      await _saving(() async {
        await _resetFrame(relPath, serial: serial);
        return true;
      }) ??
      false;

  Future<VideoFrames> _openFramesForSave() async =>
      _frames ??= await _openFrames(motionUrl);

  Future<T?> _saving<T>(Future<T> Function() run) async {
    if (_status != KeyPhotoStatus.ready) return null;
    _status = KeyPhotoStatus.saving;
    _error = null;
    notifyListeners();
    try {
      final result = await run();
      if (!_disposed) {
        _touched = false;
        _status = KeyPhotoStatus.ready;
        notifyListeners();
      }
      return result;
    } catch (e) {
      if (!_disposed) {
        _error = e;
        _status = KeyPhotoStatus.ready;
        notifyListeners();
      }
      return null;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _tileRun++;
    unawaited(_player?.dispose());
    unawaited(_frames?.close());
    super.dispose();
  }
}

/// Renders the frame at [offset] of the Live Photo motion at [motionUrl] and
/// makes it the photo's key photo, without the picker: how the viewer puts
/// back a key photo whose rendered frame the Quark lost (#4159), or undoes a
/// new choice by restoring the one before it.
Future<PhotoKeyFrame?> renderAndSaveKeyFrame({
  required String relPath,
  required String? serial,
  required Uri motionUrl,
  required Duration offset,
  Future<VideoFrames> Function(Uri url) openFrames = openVideoFrames,
  Future<PhotoKeyFrame> Function(
        String relPath, {
        String? serial,
        required Duration offset,
        required Uint8List frame,
      })
      saveFrame =
      FilesService.savePhotoKeyFrame,
}) async {
  if (!canReadVideoFrames) return null;
  final frames = await openFrames(motionUrl);
  try {
    final jpeg = await frames.frameAt(
      offset,
      longEdge: ImageViewerConfig.keyPhotoFrameEdge,
    );
    if (jpeg == null) return null;
    return await saveFrame(
      relPath,
      serial: serial,
      offset: offset,
      frame: jpeg,
    );
  } finally {
    await frames.close();
  }
}
