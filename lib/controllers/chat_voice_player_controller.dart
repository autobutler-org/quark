import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/services/decrypted_media.dart';
import 'package:quark/services/music_engine.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Plays chat's voice messages (#5837), one at a time, for the whole app.
///
/// [instance] is the app's, as `MusicPlayerController.instance` is for
/// music. A message is decrypted when it is first played and let go when
/// another one is, or by [stop]. Playing one pauses the music, and music
/// starting pauses it. A message keeps its place until [stop].
class ChatVoicePlayerController extends ChangeNotifier with SafeNotifier {
  /// Creates a player on the platform's audio engine unless overridden.
  ChatVoicePlayerController({
    MusicEngine Function()? newEngine,
    MusicPlayerController? music,
    Future<DecryptedMedia> Function({
          required String name,
          required String mime,
          required Stream<List<int>> plaintext,
        })
        openMedia =
        openDecryptedMedia,
  }) : _newEngine = newEngine ?? MusicEngine.new,
       _givenMusic = music,
       _openMedia = openMedia;

  /// The app's player.
  static final instance = ChatVoicePlayerController();

  final MusicEngine Function() _newEngine;
  final MusicPlayerController? _givenMusic;
  final Future<DecryptedMedia> Function({
    required String name,
    required String mime,
    required Stream<List<int>> plaintext,
  })
  _openMedia;

  MusicPlayerController get _music =>
      _givenMusic ?? MusicPlayerController.instance;

  /// Made by the first message played.
  MusicEngine? _engine;
  DecryptedMedia? _media;
  String? _id;

  /// Whether [_id] can play, rather than still being fetched.
  bool _ready = false;

  /// Where each message not loaded was left.
  final _places = <String, Duration>{};

  /// Counts loads, so one overtaken by a later one gives up.
  int _loads = 0;

  bool _isLoaded(String id) => _ready && id == _id;

  /// Whether attachment [id] is playing.
  bool isPlaying(String id) => _isLoaded(id) && _engine!.value.playing;

  /// Whether attachment [id] is being fetched to play.
  bool isLoading(String id) => !_ready && id == _id;

  /// Where playback of attachment [id] is.
  Duration positionOf(String id) {
    if (!_isLoaded(id)) return _places[id] ?? Duration.zero;
    final state = _engine!.value;
    return state.completed ? Duration.zero : state.position;
  }

  /// Plays [item], decrypting it with [open] first when it is not loaded, or
  /// pauses it when it is playing. Null on success, otherwise the failure,
  /// for `Errors.message`.
  Future<Object?> toggle(
    ChatAttachmentItem item,
    Stream<List<int>> Function() open,
  ) async {
    if (isLoading(item.id)) return null;
    try {
      if (isPlaying(item.id)) {
        await _engine!.pause();
        return null;
      }
      if (!_isLoaded(item.id) && !await _load(item, open)) return null;
      _music.pause();
      await _engine!.play();
      return null;
    } catch (e) {
      return e;
    }
  }

  /// Loads [item] at the place it was left. False when it was overtaken.
  Future<bool> _load(
    ChatAttachmentItem item,
    Stream<List<int>> Function() open,
  ) async {
    await _unload();
    final load = _loads;
    _id = item.id;
    notifyListeners();
    DecryptedMedia? media;
    try {
      media = await _openMedia(
        name: item.name,
        mime: item.mime,
        plaintext: open(),
      );
      if (load == _loads) await _ensureEngine().load(media.uri);
      if (load != _loads) {
        await media.release();
        return false;
      }
    } catch (_) {
      await media?.release();
      if (load != _loads) return false;
      _id = null;
      notifyListeners();
      rethrow;
    }
    _media = media;
    _ready = true;
    final place = _places.remove(item.id);
    if (place != null) await _engine!.seekTo(place);
    notifyListeners();
    return load == _loads;
  }

  MusicEngine _ensureEngine() {
    final existing = _engine;
    if (existing != null) return existing;
    _music.addListener(_onMusic);
    return _engine = _newEngine()..addListener(notifyListeners);
  }

  void _onMusic() {
    if (_music.isPlaying) pause();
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

  /// Pauses whatever is playing.
  void pause() {
    if (_ready && _engine!.value.playing) unawaited(_engine!.pause());
  }

  /// Stops, and forgets where every message was left.
  Future<void> stop() async {
    await _unload();
    _places.clear();
    notifyListeners();
  }

  /// Lets go of the message loaded, or being loaded.
  Future<void> _unload() async {
    final id = _id;
    final media = _media;
    if (id == null) return;
    if (_ready) _places[id] = positionOf(id);
    _loads++;
    _id = null;
    _media = null;
    _ready = false;
    await _engine?.unload();
    await media?.release();
  }

  @override
  void dispose() {
    unawaited(_unload());
    final engine = _engine;
    if (engine != null) {
      _music.removeListener(_onMusic);
      engine
        ..removeListener(notifyListeners)
        ..dispose();
    }
    super.dispose();
  }
}
