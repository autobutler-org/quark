import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/models/video_session.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/picture_in_picture.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:video_player/video_player.dart';

/// Owns the app's one open video, so that it can play on in a small window
/// while its page is gone (#5840).
///
/// A page makes a [VideoSession] and hands it to [own]. [shrink] keeps it when
/// the page goes, and [windowed] is what the window shows until a page takes
/// it back with [claim] or it is closed. Only one plays: opening another video
/// closes the one in the window.
///
/// [togglePoppedOut] takes the video out of Quark altogether, into the system's
/// own window (#5841). It stays with its page, or the small window, meanwhile.
///
/// Of the video, music and a chat voice message, the one started last plays
/// and the others pause. Signing out or switching to another Quark closes the
/// window, and chat locking closes it on a chat video.
class VideoWindowController extends ChangeNotifier with SafeNotifier {
  /// Creates an owner over the app's [music] and [voice] players unless
  /// overridden. [chatLocked] says whether chat is locked whenever
  /// [accountChanges] fires.
  VideoWindowController({
    MusicPlayerController? music,
    ChatVoicePlayerController? voice,
    Listenable? accountChanges,
    bool Function()? chatLocked,
    PictureInPicture? pictureInPicture,
  }) : _givenMusic = music,
       _givenVoice = voice,
       _accountChanges =
           accountChanges ??
           Listenable.merge([
             AppSettings.instance.sessionTokenNotifier,
             AppSettings.instance.activeHostNotifier,
             ChatKeysController.instance,
           ]),
       _chatLocked =
           chatLocked ?? (() => !ChatKeysController.instance.isUnlocked),
       _system = pictureInPicture ?? PictureInPicture() {
    _system.onChanged = _onSystemWindow;
  }

  /// The app's.
  static final instance = VideoWindowController();

  /// How long after the picture moves a pause is taken for the browser's own,
  /// which it makes when a video leaves the document, however briefly.
  static const moveTime = Duration(milliseconds: 500);

  /// How long an iPhone gets to open its own window as Quark goes to the
  /// background, before the video is paused.
  static const popOutTime = Duration(seconds: 1);

  final MusicPlayerController? _givenMusic;
  final ChatVoicePlayerController? _givenVoice;
  final Listenable _accountChanges;
  final bool Function() _chatLocked;
  final PictureInPicture _system;

  MusicPlayerController get _music =>
      _givenMusic ?? MusicPlayerController.instance;
  ChatVoicePlayerController get _voice =>
      _givenVoice ?? ChatVoicePlayerController.instance;

  VideoSession? _session;
  bool _small = false;
  (String?, String?)? _account;
  bool _videoPlaying = false;
  bool _musicPlaying = false;
  bool _voicePlaying = false;
  DateTime? _movedAt;
  bool _canPopOut = false;
  bool _isPoppedOut = false;
  AppLifecycleListener? _lifecycle;
  Timer? _hiding;
  int _pausesInFlight = 0;
  bool _playedBeforeHiding = false;
  bool _resumes = false;

  static (String?, String?) get _currentAccount =>
      (AppSettings.instance.activeHost, AppSettings.instance.sessionToken);

  /// The video in the small window, null when there is none.
  VideoSession? get windowed => _small ? _session : null;

  /// The video in the system's window, null when there is none.
  VideoSession? get poppedOut => _isPoppedOut ? _session : null;

  /// Whether the app is itself the system's window while [poppedOut], and
  /// should show the video alone.
  bool get fillsApp => _system.shrinksApp;

  /// Whether the video on [player] can go to the system's window.
  bool canPopOut(VideoPlayerController player) =>
      _canPopOut && identical(_session?.player, player);

  /// Moves the video to the system's window, or back. False when the system
  /// refused.
  Future<bool> togglePoppedOut() async {
    final session = _session;
    if (session == null) return false;
    if (_isPoppedOut) {
      await _system.stop();
      return true;
    }
    return _system.start(
      session.player,
      aspectRatio: _aspectRatio(session),
      area: _area(session),
    );
  }

  /// Makes [session], whose page is showing, the one video that plays. A page
  /// says so again when its video plays after another was opened over it.
  void own(VideoSession session) {
    if (identical(session, _session)) return;
    _closeWindow();
    // Another page's, lying under this one.
    _session?.player.pause();
    _letGo();
    _session = session;
    _videoPlaying = false;
    _musicPlaying = _music.isPlaying;
    _voicePlaying = _voice.playing;
    session.player.addListener(_onVideo);
    _music.addListener(_onMusic);
    _voice.addListener(_onVoice);
    _accountChanges.addListener(_onAccount);
    _lifecycle = AppLifecycleListener(
      onInactive: () => _playedBeforeHiding =
          _pausesInFlight == 0 && session.player.value.isPlaying,
      onPause: _onHidden,
      // Before onResume, which a window on Android never gets to.
      onShow: _onShown,
    );
    _onVideo();
    unawaited(_askSystem());
  }

  /// Keeps [session] playing in the window as its page leaves.
  void shrink(VideoSession session) {
    own(session);
    _small = true;
    _account = _currentAccount;
    _movedAt = DateTime.now();
    // The page underneath may list how far the video was watched.
    unawaited(session.playback?.flush());
    notifyListeners();
  }

  /// Takes the video in the window for the page opening on [id], or closes it
  /// when it is another. The page may show the picture from the next frame on:
  /// until then the window does.
  VideoSession? claim(Object id) {
    final session = windowed;
    if (session == null) return null;
    if (session.id != id) {
      _closeWindow();
      return null;
    }
    _small = false;
    _movedAt = DateTime.now();
    notifyListeners();
    return session;
  }

  /// Ends [session], wherever it shows.
  Future<void> close(VideoSession session, {bool savePlace = true}) {
    if (identical(session, _session)) {
      _letGo();
      notifyListeners();
    }
    return session.dispose(savePlace: savePlace);
  }

  /// Forgets [session], whose page frees the player itself.
  void disown(VideoSession session) {
    if (identical(session, _session)) _letGo();
  }

  /// Pauses the video in the window, or plays it on.
  void togglePlay() {
    final player = windowed?.player;
    if (player == null) return;
    player.value.isPlaying ? pause() : unawaited(player.play());
  }

  /// Pauses the video, on its page or in a window, and keeps it from playing on
  /// by itself.
  void pause() {
    _movedAt = null;
    _resumes = false;
    final player = _session?.player;
    if (player != null) unawaited(_pausePlayer(player));
  }

  Future<void> _pausePlayer(VideoPlayerController player) async {
    _pausesInFlight++;
    try {
      await player.pause();
    } finally {
      _pausesInFlight--;
    }
  }

  void _closeWindow({bool savePlace = true}) {
    final session = windowed;
    if (session != null) unawaited(close(session, savePlace: savePlace));
  }

  void _letGo() {
    final session = _session;
    if (session == null) return;
    session.player.removeListener(_onVideo);
    _music.removeListener(_onMusic);
    _voice.removeListener(_onVoice);
    _accountChanges.removeListener(_onAccount);
    _lifecycle?.dispose();
    _hiding?.cancel();
    _playedBeforeHiding = false;
    _resumes = false;
    if (_isPoppedOut) unawaited(_system.stop());
    _isPoppedOut = false;
    if (_canPopOut) unawaited(_system.disarm());
    _session = null;
    _small = false;
    _movedAt = null;
  }

  // Each of these counts only a start: a player told to pause still reports
  // that it plays for a moment.

  void _onVideo() {
    final value = _session!.player.value;
    final was = _videoPlaying;
    _videoPlaying = value.isPlaying;
    if (value.isPlaying == was) return;
    _armSystem();
    if (value.isPlaying) {
      _voice.pause();
      _music.pause();
      return;
    }
    final movedAt = _movedAt;
    if (movedAt != null &&
        DateTime.now().difference(movedAt) < moveTime &&
        !value.isCompleted &&
        !value.hasError) {
      _movedAt = null;
      unawaited(_session!.player.play());
    }
  }

  void _onMusic() {
    final was = _musicPlaying;
    _musicPlaying = _music.isPlaying;
    if (_musicPlaying && !was) pause();
  }

  void _onVoice() {
    final was = _voicePlaying;
    _voicePlaying = _voice.playing;
    if (_voicePlaying && !was) pause();
  }

  Future<void> _askSystem() async {
    final canPopOut = await _system.isSupported();
    if (isDisposed || canPopOut == _canPopOut) return;
    _canPopOut = canPopOut;
    _armSystem();
    notifyListeners();
  }

  /// A phone opens its window by itself when the user goes to the home screen
  /// with a video playing.
  void _armSystem() {
    final session = _session;
    if (!_canPopOut || session == null) return;
    unawaited(
      session.player.value.isPlaying
          ? _system.arm(
              session.player,
              aspectRatio: _aspectRatio(session),
              area: _area(session),
            )
          : _system.disarm(),
    );
  }

  static double _aspectRatio(VideoSession session) {
    final ratio = session.player.value.aspectRatio;
    return session.edits.rotation % 180 == 0 ? ratio : 1 / ratio;
  }

  /// Where the picture is on the screen, for the window to grow out of.
  static Rect? _area(VideoSession session) {
    final box = session.pictureKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  void _onSystemWindow(bool isOpen, {bool closed = false}) {
    final session = _session;
    if (session == null || isOpen == _isPoppedOut) return;
    _isPoppedOut = isOpen;
    _resumes = false;
    if (!isOpen) {
      if (closed) _playedBeforeHiding = false;
      unawaited(_comeBack(session, closed: closed));
    }
    notifyListeners();
  }

  /// Takes over what was done in the system's window. Its buttons work the
  /// platform's player directly, which leaves the plugin's own clock stopped
  /// or running.
  Future<void> _comeBack(VideoSession session, {required bool closed}) async {
    final player = session.player;
    final plays = !closed && player.value.isPlaying;
    await (plays ? player.play() : _pausePlayer(player));
    final position = await player.position;
    if (position == null) return;
    if (!plays) await player.seekTo(position);
    await session.savePlace(position);
  }

  /// Whether [_session]'s player leaves pausing in the background to this.
  bool get _pausesHidden =>
      _session?.player.videoPlayerOptions?.allowBackgroundPlayback ?? false;

  void _onHidden() {
    if (!_pausesHidden) return;
    // Android's window counts as shown, so there it has just been closed.
    if (defaultTargetPlatform != TargetPlatform.iOS) return _hide();
    if (!_isPoppedOut) _hiding = Timer(popOutTime, _hide);
  }

  void _hide() {
    if (_isPoppedOut && !fillsApp) return;
    final resumes = _playedBeforeHiding;
    _playedBeforeHiding = false;
    pause();
    _resumes = resumes;
  }

  void _onShown() {
    _hiding?.cancel();
    if (!_resumes) return;
    _resumes = false;
    unawaited(_session?.player.play());
  }

  void _onAccount() {
    final session = _session;
    if (session == null) return;
    if (_currentAccount != _account) {
      // The place belongs to the account, and the Quark, that was left.
      _closeWindow(savePlace: false);
    } else if (session.isChat && _chatLocked()) {
      _closeWindow();
    }
  }

  /// A page opens and closes a video while it is being built or taken down,
  /// when the window above it can't be marked to build again. It is told after
  /// the frame instead.
  @override
  void notifyListeners() {
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase != SchedulerPhase.persistentCallbacks) {
      super.notifyListeners();
      return;
    }
    scheduler.addPostFrameCallback((_) => super.notifyListeners());
  }

  @override
  void dispose() {
    _closeWindow();
    _letGo();
    super.dispose();
  }
}
