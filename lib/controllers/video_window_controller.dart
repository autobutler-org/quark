import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/models/video_session.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';

/// Owns the app's one open video, so that it can play on in a small window
/// while its page is gone (#5840).
///
/// A page makes a [VideoSession] and hands it to [own]. [shrink] keeps it when
/// the page goes, and [windowed] is what the window shows until a page takes
/// it back with [claim] or it is closed. Only one plays: opening another video
/// closes the one in the window.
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
           chatLocked ?? (() => !ChatKeysController.instance.isUnlocked);

  /// The app's.
  static final instance = VideoWindowController();

  /// How long after the picture moves a pause is taken for the browser's own,
  /// which it makes when a video leaves the document, however briefly.
  static const moveTime = Duration(milliseconds: 500);

  final MusicPlayerController? _givenMusic;
  final ChatVoicePlayerController? _givenVoice;
  final Listenable _accountChanges;
  final bool Function() _chatLocked;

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

  static (String?, String?) get _currentAccount =>
      (AppSettings.instance.activeHost, AppSettings.instance.sessionToken);

  /// The video in the small window, null when there is none.
  VideoSession? get windowed => _small ? _session : null;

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
    _onVideo();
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
    player.value.isPlaying ? _pause() : unawaited(player.play());
  }

  void _pause() {
    _movedAt = null;
    unawaited(_session?.player.pause());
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
    if (_musicPlaying && !was) _pause();
  }

  void _onVoice() {
    final was = _voicePlaying;
    _voicePlaying = _voice.playing;
    if (_voicePlaying && !was) _pause();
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
