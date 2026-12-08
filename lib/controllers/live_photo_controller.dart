import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:video_player/video_player.dart';

/// Where the motion half of the Live Photo on screen stands.
enum LiveMotionStatus {
  /// No motion is loaded: the photo is not a Live Photo, or none is on screen.
  none,

  /// The motion is still loading.
  loading,

  /// The motion can play.
  ready,

  /// The motion could not be loaded, for example HEVC in a browser that
  /// cannot decode it.
  unplayable,
}

/// Plays the motion half of the Live Photo on screen the way iPhone Photos
/// does: once from the start with its sound, then back to the still, and
/// never in a loop (#4158).
///
/// [load] takes the motion's URL when a Live Photo comes on screen and
/// [clear] drops it when the viewer moves on. [play] runs the motion once
/// with sound, [playHint] runs only its muted tail, and [stop] ends either
/// early. [playing] is true exactly while the motion should be visible over
/// the still, so a widget fades on it.
///
/// A photo that asked for a hint in [load] sets [hintPending] once it is
/// ready. The widget showing the motion answers with [playHint], or with
/// [skipHint] under reduced motion, because only a widget can read that
/// setting.
class LivePhotoController extends ChangeNotifier {
  /// Creates the controller. [createPlayer] builds the video player for a
  /// motion URL; a test passes its own.
  LivePhotoController({VideoPlayerController Function(Uri url)? createPlayer})
    : _createPlayer = createPlayer ?? VideoPlayerController.networkUrl;

  final VideoPlayerController Function(Uri url) _createPlayer;

  VideoPlayerController? _player;
  LiveMotionStatus _status = LiveMotionStatus.none;
  bool _playing = false;
  bool _hintPending = false;
  bool _muted = false;
  // Whether the run in progress is the audible one ([play]) and not the hint.
  bool _audible = false;
  bool _disposed = false;

  // Bumped by every play and stop, so a play that was still seeking when the
  // finger lifted does not start afterwards.
  int _run = 0;

  /// The player to draw, once [status] is [LiveMotionStatus.ready].
  VideoPlayerController? get player => _player;

  /// Where the motion stands.
  LiveMotionStatus get status => _status;

  /// Whether the motion is playing and should cover the still.
  bool get playing => _playing;

  /// Whether the motion is ready and still owes its arrival hint.
  bool get hintPending => _hintPending && _status == LiveMotionStatus.ready;

  /// Loads the motion at [url], replacing whatever was loaded. With [hint],
  /// [hintPending] turns true once it is ready.
  Future<void> load(Uri url, {bool hint = false}) async {
    _release();
    final player = _createPlayer(url);
    _player = player;
    _status = LiveMotionStatus.loading;
    _hintPending = hint;
    notifyListeners();
    var playable = false;
    try {
      await player.setLooping(false);
      await player.initialize();
      // A browser can load a codec it cannot decode as sound with no picture.
      playable = !player.value.hasError && !player.value.size.isEmpty;
    } catch (_) {
      // Left unplayable below.
    }
    if (_disposed || _player != player) return;
    if (playable) player.addListener(_onPlayerValue);
    _status = playable ? LiveMotionStatus.ready : LiveMotionStatus.unplayable;
    notifyListeners();
  }

  /// Whether [play] runs silent. A mute toggle sets it; [playHint] stays
  /// silent either way.
  bool get muted => _muted;

  /// Plays the whole motion once. Sound is on unless [setMuted] said otherwise.
  Future<void> play() => _playFrom((_) => Duration.zero, audible: true);

  /// Turns the motion's sound off or on. A motion started by [play] changes
  /// immediately; the hint stays silent.
  void setMuted(bool muted) {
    _muted = muted;
    if (_playing && _audible) unawaited(_player?.setVolume(muted ? 0 : 1));
    notifyListeners();
  }

  /// Plays the last [ImageViewerConfig.liveHintLength] of the motion once,
  /// muted, ending on the still.
  Future<void> playHint() => _playFrom((duration) {
    final start = duration - ImageViewerConfig.liveHintLength;
    return start.isNegative ? Duration.zero : start;
  }, audible: false);

  /// Gives up the arrival hint without playing it.
  void skipHint() => _hintPending = false;

  /// Ends playback early and returns to the still.
  void stop() {
    _run++;
    if (!_playing) return;
    _playing = false;
    unawaited(_player?.pause());
    notifyListeners();
  }

  /// Drops the loaded motion, back to [LiveMotionStatus.none].
  void clear() {
    if (_player == null && _status == LiveMotionStatus.none) return;
    _release();
    notifyListeners();
  }

  Future<void> _playFrom(
    Duration Function(Duration duration) start, {
    required bool audible,
  }) async {
    final player = _player;
    if (player == null || _status != LiveMotionStatus.ready) return;
    _hintPending = false;
    final run = ++_run;
    // Seek before the motion shows, so it never fades in on a stale frame.
    await player.seekTo(start(player.value.duration));
    if (_disposed || run != _run || _player != player) return;
    _audible = audible;
    _playing = true;
    await player.setVolume(audible && !_muted ? 1 : 0);
    if (_disposed || run != _run || _player != player) return;
    notifyListeners();
    await player.play();
  }

  void _onPlayerValue() {
    final value = _player?.value;
    if (value == null) return;
    if (value.hasError) {
      _run++;
      _playing = false;
      _status = LiveMotionStatus.unplayable;
      notifyListeners();
      return;
    }
    if (!_playing) return;
    final ended =
        value.isCompleted ||
        (value.duration > Duration.zero && value.position >= value.duration);
    if (!ended) return;
    _playing = false;
    notifyListeners();
  }

  void _release() {
    _run++;
    final player = _player;
    _player = null;
    _status = LiveMotionStatus.none;
    _playing = false;
    _hintPending = false;
    if (player == null) return;
    player.removeListener(_onPlayerValue);
    unawaited(player.dispose());
  }

  @override
  void dispose() {
    _disposed = true;
    _release();
    super.dispose();
  }
}
