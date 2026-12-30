import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_keys_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/models/chat_voice_track.dart';
import 'package:quark/models/media_session_item.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/chat_attachment_download.dart';
import 'package:quark/services/decrypted_media.dart';
import 'package:quark/services/media_session.dart';
import 'package:quark/services/media_session_coordinator.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/yield_playback.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Plays chat's voice messages for the whole app (#5837, #5838).
///
/// [instance] is the app's, as `MusicPlayerController.instance` is for
/// music. [play] takes a run, the message pressed and the voice messages right
/// after it, and plays them one after another. The run carries what each needs,
/// so it goes on when the channel, or Chat, is left, and [track] is what the
/// player bar shows.
///
/// A message is decrypted while the one before it plays, and its decrypted copy
/// is let go once it has played. One that won't download or open is tried again
/// when its turn comes, then skipped, and [notice] says so. A message left
/// partway keeps its place until [stop].
///
/// Playing pauses the music, which picks up again after the last message.
/// Music starting pauses the message, as anything given to [yieldTo] does. The
/// system's media controls work it, and show only "Voice message", since anyone
/// can see a locked phone. Signing out, switching to another Quark and chat
/// locking all [stop] it.
class ChatVoicePlayerController extends ChangeNotifier with SafeNotifier {
  /// Creates a player on the platform's audio engine unless overridden.
  /// [openTrack] decrypts a message, and [chatLocked] says whether chat is
  /// locked whenever [accountChanges] fires.
  ChatVoicePlayerController({
    MusicEngine Function()? newEngine,
    MusicPlayerController? music,
    MediaSession? mediaSession,
    Stream<List<int>> Function(ChatVoiceTrack track) openTrack = _openTrack,
    Future<DecryptedMedia> Function({
          required String name,
          required String mime,
          required Stream<List<int>> plaintext,
        })
        openMedia =
        openDecryptedMedia,
    Listenable? accountChanges,
    bool Function()? chatLocked,
  }) : _newEngine = newEngine ?? MusicEngine.new,
       _givenMusic = music,
       _givenSession = mediaSession,
       _openPlaintext = openTrack,
       _openMedia = openMedia,
       _accountChanges =
           accountChanges ??
           Listenable.merge([
             AppSettings.instance.sessionTokenNotifier,
             AppSettings.instance.activeHostNotifier,
             ChatKeysController.instance,
           ]),
       _chatLocked =
           chatLocked ?? (() => !ChatKeysController.instance.isUnlocked) {
    _account = _currentAccount;
    _accountChanges.addListener(_onAccountChanged);
  }

  /// The app's player.
  static final instance = ChatVoicePlayerController();

  /// How long the bar still says that the last messages of a run were skipped.
  static const noticeTime = Duration(seconds: 4);

  static Stream<List<int>> _openTrack(ChatVoiceTrack track) =>
      openChatAttachment(
        track.file,
        channelId: track.channelId,
        crypto: ChatKeysController.instance.crypto,
      );

  static (String?, String?) get _currentAccount =>
      (AppSettings.instance.activeHost, AppSettings.instance.sessionToken);

  final MusicEngine Function() _newEngine;
  final MusicPlayerController? _givenMusic;
  final MediaSession? _givenSession;
  final Stream<List<int>> Function(ChatVoiceTrack track) _openPlaintext;
  final Future<DecryptedMedia> Function({
    required String name,
    required String mime,
    required Stream<List<int>> plaintext,
  })
  _openMedia;
  final Listenable _accountChanges;
  final bool Function() _chatLocked;
  late (String?, String?) _account;

  MusicPlayerController get _music =>
      _givenMusic ?? MusicPlayerController.instance;

  /// Both made by the first message played.
  MusicEngine? _engine;
  MediaSession? _session;
  StreamSubscription<void>? _advances;

  /// The messages playing one after another, and which is playing.
  List<ChatVoiceTrack> _run = const [];
  int _at = 0;

  /// The attachment being fetched or loaded, null with neither.
  String? _id;

  /// Whether [_id] can play, rather than still being fetched.
  bool _ready = false;

  /// Whether what is being fetched should play once it can.
  bool _wanted = false;

  /// Whether the end of the message loaded was handled.
  bool _ended = false;

  /// The decrypted copy of the message at [_at], and of the one after it.
  _Decrypted? _current;
  _Decrypted? _next;

  /// The positions in [_run] of the messages that wouldn't play.
  final _skipped = <int>{};
  Timer? _noticeTimer;

  /// Where each message not loaded was left.
  final _places = <String, Duration>{};

  /// Whether music was playing when the voice messages started, and whether it
  /// was at its last change.
  bool _resumeMusic = false;
  bool _musicPlaying = false;

  /// Counts loads, so one overtaken by a later one gives up.
  int _loads = 0;

  final _opened = StreamController<ChatVoiceTrack>.broadcast();

  bool _isLoaded(String id) => _ready && id == _id;

  /// The message playing, being fetched or paused, null when there is none.
  ChatVoiceTrack? get track => _at < _run.length ? _run[_at] : null;

  /// Whether [track] is playing.
  bool get playing => _ready && _engine!.value.playing;

  /// Whether [track] is being fetched to play.
  bool get loading => _id != null && !_ready;

  /// Whether another message follows [track].
  bool get hasNext => _at + 1 < _run.length;

  /// How far through [track] playback is, from 0 to 1.
  double get progress {
    final track = this.track;
    final length = track?.duration.inMilliseconds ?? 0;
    return length == 0
        ? 0
        : (positionOf(track!.file.id).inMilliseconds / length).clamp(0.0, 1.0);
  }

  /// How fast messages play; the device remembers it.
  double get speed => AppSettings.instance.chatVoiceSpeed.value;

  /// What to say about messages skipped just before [track], ready for a user
  /// to read; null when there were none.
  String? get notice {
    var count = 0;
    var at = _skipped.contains(_at) ? _at : _at - 1;
    for (; _skipped.contains(at); at--) {
      count++;
    }
    return count == 0 ? null : Errors.voiceMessagesSkipped(count);
  }

  /// The message each time [open] asks to go to one.
  Stream<ChatVoiceTrack> get opened => _opened.stream;

  /// Asks a chat page that is open to go to [track], which its URL can't when
  /// it already names the message.
  void open(ChatVoiceTrack track) => _opened.add(track);

  /// Whether attachment [id] is playing.
  bool isPlaying(String id) => id == _id && playing;

  /// Whether attachment [id] is being fetched to play.
  bool isLoading(String id) => id == _id && loading;

  /// Where playback of attachment [id] is.
  Duration positionOf(String id) {
    if (!_isLoaded(id)) return _places[id] ?? Duration.zero;
    final state = _engine!.value;
    return state.completed ? Duration.zero : state.position;
  }

  /// Plays attachment [id] and the rest of the run that [findRun] says starts
  /// with it, in place of whatever was playing. When it is loaded already it
  /// pauses or plays on. Null on success, otherwise the failure, for
  /// `Errors.message`.
  Future<Object?> play(
    String id,
    Future<List<ChatVoiceTrack>> Function() findRun,
  ) async {
    if (isLoading(id)) return null;
    if (_isLoaded(id)) return togglePlay();
    final letGo = _letGo();
    final load = _loads;
    _run = const [];
    _at = 0;
    _skipped.clear();
    _id = id;
    _wanted = true;
    notifyListeners();
    await letGo;
    try {
      final run = await findRun();
      if (load != _loads) return null;
      if (run.isEmpty) throw StateError('no voice message $id');
      _run = List.unmodifiable(run);
      notifyListeners();
      if (await _load(load)) await _start();
      return null;
    } catch (e) {
      if (load != _loads) return null;
      if (!_ready) unawaited(_end());
      return e;
    }
  }

  /// Pauses [track], or plays it, fetching it again when it wouldn't play.
  /// Null on success, otherwise the failure.
  Future<Object?> togglePlay() async {
    if (track == null || loading) return null;
    if (!_ready) {
      _skipped.remove(_at);
      unawaited(_moveTo(_at));
      return null;
    }
    try {
      if (playing) {
        await _engine!.pause();
      } else {
        _wanted = true;
        await _start();
      }
      return null;
    } catch (e) {
      return e;
    }
  }

  /// Moves on to the next message; at the last one, stays.
  void next() {
    if (hasNext) unawaited(_moveTo(_at + 1));
  }

  /// Moves attachment [id] to [position], now or for when it is played.
  void seek(String id, Duration position) {
    if (_isLoaded(id)) {
      unawaited(_engine!.seekTo(position));
    } else {
      _places[id] = position;
      notifyListeners();
    }
  }

  /// Plays at the next of [AppSettings.chatVoiceSpeeds], the slowest after the
  /// fastest.
  void cycleSpeed() {
    const speeds = AppSettings.chatVoiceSpeeds;
    final next = speeds[(speeds.indexOf(speed) + 1) % speeds.length];
    unawaited(AppSettings.instance.setChatVoiceSpeed(next));
    if (_ready) unawaited(_engine!.setSpeed(next));
    notifyListeners();
  }

  /// Pauses whatever is playing, and keeps what is being fetched from starting.
  void pause() {
    _wanted = false;
    if (playing) unawaited(_engine!.pause());
  }

  /// Pauses whenever [source] starts playing, which [isPlaying] reads, for as
  /// long as [source] lives. Music that a message had paused then stays paused.
  void yieldTo(Listenable source, bool Function() isPlaying) =>
      yieldPlayback(source, isPlaying, () {
        _resumeMusic = false;
        pause();
      });

  /// Ends the run, as closing the bar does. The message keeps its place, and
  /// music stays paused.
  Future<void> close() => _end();

  /// Ends the run, and forgets where every message was left.
  Future<void> stop() async {
    final end = _end();
    _places.clear();
    await end;
  }

  /// Plays the message at [index], or the first after it that opens. With none
  /// left the run ends, once the bar has said what was skipped.
  Future<void> _moveTo(int index) async {
    final next = _next;
    final prepared = next?.index == index ? next : null;
    if (prepared != null) _next = null;
    final letGo = _letGo();
    final load = _loads;
    _wanted = true;
    _at = index;
    _id = _run[index].file.id;
    notifyListeners();
    await letGo;
    if (load != _loads) {
      unawaited(prepared?.drop());
      return;
    }
    for (var at = index; at < _run.length; at++) {
      _at = at;
      _id = _run[at].file.id;
      notifyListeners();
      try {
        if (!await _load(load, at == index ? prepared : null)) return;
      } catch (e) {
        if (load != _loads) return;
        debugPrint('[chat_voice_player_controller.dart] skipped one: $e');
        _skipped.add(at);
        continue;
      }
      try {
        await _start();
      } catch (_) {
        // A browser that blocks playback leaves the message paused.
      }
      return;
    }
    _id = null;
    _noticeTimer = Timer(noticeTime, () => unawaited(_end(finished: true)));
    notifyListeners();
  }

  /// Loads the message at [_at], [prepared] or decrypted now, at the place it
  /// was left. False when load [load] was overtaken; throws when the message
  /// won't open.
  Future<bool> _load(int load, [_Decrypted? prepared]) async {
    final current = _current = prepared ?? _decrypt(_at);
    try {
      final media = await current.media;
      if (load != _loads) return false;
      final engine = _ensureEngine();
      await engine.load(media.uri);
      if (load != _loads) return false;
      await _settle(engine);
      if (load != _loads) return false;
    } catch (_) {
      if (load != _loads) return false;
      _current = null;
      unawaited(current.drop());
      rethrow;
    }
    _places.remove(_id);
    _ended = false;
    _ready = true;
    notifyListeners();
    return true;
  }

  /// Gives the message [engine] just took up its speed and its place.
  Future<void> _settle(MusicEngine engine) async {
    final place = _places[_id];
    if (speed != 1) await engine.setSpeed(speed);
    if (place != null && place > Duration.zero) await engine.seekTo(place);
  }

  /// Starts the message loaded, unless a [pause] came meanwhile, and gets the
  /// one after it ready.
  Future<void> _start() async {
    if (_wanted) {
      if (_music.isPlaying) {
        _resumeMusic = true;
        _music.pause();
      }
      await _engine!.play();
    }
    unawaited(_prepareNext());
  }

  /// Decrypts the next message and queues it in the engine. A failure is left
  /// for its turn, when it is tried again.
  Future<void> _prepareNext() async {
    final engine = _engine;
    if (!_ready || !hasNext || _next != null || engine == null) return;
    final next = _next = _decrypt(_at + 1);
    try {
      final media = await next.media;
      if (identical(next, _next)) await engine.setNext(media.uri);
    } catch (_) {
      if (!identical(next, _next)) return;
      _next = null;
      unawaited(next.drop());
    }
  }

  _Decrypted _decrypt(int index) {
    final track = _run[index];
    return _Decrypted(
      index,
      _openPlaintext(track),
      (plaintext) => _openMedia(
        name: track.file.name,
        mime: track.file.mime,
        plaintext: plaintext,
      ),
    );
  }

  /// The engine has moved on to the message [_prepareNext] queued.
  void _onAdvanced() {
    final next = _next;
    if (next == null || !_ready) return;
    unawaited(_current?.drop());
    _current = next;
    _next = null;
    _at = next.index;
    _id = _run[_at].file.id;
    unawaited(_settle(_engine!));
    _places.remove(_id);
    unawaited(_prepareNext());
  }

  void _onEngine() {
    final track = this.track;
    if (!_ready || track == null) return;
    final value = _engine!.value;
    _session?.update(
      item: const MediaSessionItem(
        id: 'voice-message',
        title: ChatVoiceItem.label,
      ),
      playing: value.playing,
      position: value.position,
      duration: value.duration > Duration.zero
          ? value.duration
          : track.duration,
      speed: value.speed,
    );
    notifyListeners();
    if (!value.completed) {
      _ended = false;
    } else if (!_ended) {
      _ended = true;
      unawaited(hasNext ? _moveTo(_at + 1) : _end(finished: true));
    }
  }

  MusicEngine _ensureEngine() {
    final existing = _engine;
    if (existing != null) return existing;
    _musicPlaying = _music.isPlaying;
    _music.addListener(_onMusic);
    _session = (_givenSession ?? MediaSessionCoordinator.instance.join())
      ..bind(
        MediaSessionActions(
          play: () {
            if (!playing) unawaited(togglePlay());
          },
          pause: pause,
          next: next,
          previous: () => _seekLoaded((_) => Duration.zero),
          seekTo: (position) => _seekLoaded((_) => position),
          seekBackward: () =>
              _seekLoaded((at) => at - MusicPlayerController.skipBackBy),
          seekForward: () =>
              _seekLoaded((at) => at + MusicPlayerController.skipForwardBy),
          // The system session takes these once, from whoever plays first.
          seekBackwardBy: MusicPlayerController.skipBackBy,
          seekForwardBy: MusicPlayerController.skipForwardBy,
        ),
      );
    final engine = _engine = _newEngine()..addListener(_onEngine);
    _advances = engine.advanced.listen((_) => _onAdvanced());
    return engine;
  }

  /// Moves the message loaded to where [to] says from where it is.
  void _seekLoaded(Duration Function(Duration at) to) {
    final track = this.track;
    if (!_ready || track == null) return;
    final target = to(_engine!.value.position);
    seek(
      track.file.id,
      target < Duration.zero
          ? Duration.zero
          : target > track.duration
          ? track.duration
          : target,
    );
  }

  // Only a start counts: the music being paused still reports that it plays
  // for a moment.
  void _onMusic() {
    final now = _music.isPlaying;
    final started = now && !_musicPlaying;
    _musicPlaying = now;
    if (!started) return;
    _resumeMusic = false;
    pause();
  }

  void _onAccountChanged() {
    final account = _currentAccount;
    if (account == _account && !_chatLocked()) return;
    _account = account;
    unawaited(stop());
  }

  /// Ends the run. The music it paused picks up when it [finished].
  Future<void> _end({bool finished = false}) async {
    final resumeMusic = finished && _resumeMusic;
    _resumeMusic = false;
    final letGo = _letGo();
    final load = _loads;
    _run = const [];
    _at = 0;
    _skipped.clear();
    _session?.clear();
    notifyListeners();
    await letGo;
    if (resumeMusic && load == _loads && _music.track != null) _music.play();
  }

  /// Lets go of the message loaded, or being loaded, and the one after it.
  /// Everything but the engine is done when this returns its future.
  Future<void> _letGo() async {
    _loads++;
    _noticeTimer?.cancel();
    final id = _id;
    final current = _current;
    final next = _next;
    final wasReady = _ready;
    if (wasReady && id != null) _places[id] = positionOf(id);
    _id = null;
    _current = null;
    _next = null;
    _ready = false;
    if (current == null && next == null) return;
    // The player lets go of the file before it is deleted.
    await _engine?.unload();
    unawaited(next?.drop());
    final dropped = current?.drop();
    if (wasReady) await dropped;
  }

  @override
  void dispose() {
    _accountChanges.removeListener(_onAccountChanged);
    unawaited(_letGo());
    _session?.clear();
    final engine = _engine;
    if (engine != null) {
      _music.removeListener(_onMusic);
      unawaited(_advances?.cancel());
      engine
        ..removeListener(_onEngine)
        ..dispose();
    }
    unawaited(_opened.close());
    super.dispose();
  }
}

/// The decrypted copy of the message at [index] in a run, perhaps still being
/// made.
class _Decrypted {
  _Decrypted(
    this.index,
    Stream<List<int>> plaintext,
    Future<DecryptedMedia> Function(Stream<List<int>> plaintext) open,
  ) {
    media = open(
      plaintext.map(
        (chunk) => _dropped ? throw StateError('no longer wanted') : chunk,
      ),
    );
  }

  final int index;
  late final Future<DecryptedMedia> media;
  bool _dropped = false;

  /// Deletes the copy, or stops making it.
  Future<void> drop() async {
    _dropped = true;
    try {
      await (await media).release();
    } catch (_) {
      // It never opened, so there is nothing to delete.
    }
  }
}
