import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:quark/controllers/chat_room_controller.dart';
import 'package:quark/controllers/chat_voice_player_controller.dart';
import 'package:quark/controllers/music_player_controller.dart';
import 'package:quark/services/voice_message_recorder.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/safe_set_state_mixin.dart';
import 'package:quark/utils/voice_memo_name.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A voice message ready to wait in a composer: the file, its name and type,
/// and what makes it a voice message.
typedef RecordedVoiceMessage = ({
  String name,
  String mime,
  Uint8List bytes,
  ChatVoiceItem voice,
});

/// Records one chat voice message at a time (#5837).
///
/// [start] asks for the microphone and records for one channel. [finish]
/// stops and hands the recording to the `onRecorded` that [start] was given,
/// which is also what a phone call, an unplugged microphone or [dispose]
/// does, so only [discard] loses anything. Each recording gets a recorder of
/// its own, and nothing touches the microphone before the first [start]. A
/// voice room has the microphone to itself, so [start] is refused in one
/// (#5943).
class ChatVoiceRecorderController extends ChangeNotifier with SafeNotifier {
  /// Creates a controller with the real microphone unless overridden.
  ChatVoiceRecorderController({
    VoiceMessageRecorder Function() newRecorder = VoiceMessageRecorder.new,
    bool? isSupported,
    void Function()? pausePlayback,
    bool Function()? isInRoom,
    bool web = kIsWeb,
    DateTime Function() now = DateTime.now,
  }) : _newRecorder = newRecorder,
       isSupported = isSupported ?? VoiceMessageRecorder.isSupported,
       _pausePlayback = pausePlayback ?? _pauseEverything,
       _isInRoom = isInRoom ?? (() => ChatRoomController.instance.isIn),
       _web = web,
       _now = now;

  static void _pauseEverything() {
    MusicPlayerController.instance.pause();
    ChatVoicePlayerController.instance.pause();
  }

  /// Whether this platform records voice messages at all.
  final bool isSupported;

  final VoiceMessageRecorder Function() _newRecorder;
  final void Function() _pausePlayback;
  final bool Function() _isInRoom;
  final bool _web;
  final DateTime Function() _now;

  int? _channelId;
  ChatVoiceRecordingItem? _item;
  VoiceMessageRecorder? _recorder;
  void Function(RecordedVoiceMessage recorded)? _onRecorded;
  void Function(String message)? _onFailed;
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _levels = <double>[];
  DateTime? _startedAt;
  Future<bool>? _finishing;

  /// Counts recordings, so one discarded while the microphone was starting
  /// gives up.
  int _run = 0;

  /// The channel being recorded for, or null when nothing is.
  int? get channelId => _channelId;

  /// The recording as [channelId]'s composer shows it, or null for every
  /// other channel's.
  ChatVoiceRecordingItem? itemFor(int channelId) =>
      channelId == _channelId ? _item : null;

  /// Asks for the microphone and starts recording for [channelId]. Does
  /// nothing while another recording runs.
  ///
  /// [onRecorded] gets the recording however it ends short of [discard], and
  /// may be called after [dispose]. [onFailed] gets copy for the user when
  /// it can't start, as in a voice room, or came out empty.
  Future<void> start(
    int channelId, {
    required void Function(RecordedVoiceMessage recorded) onRecorded,
    required void Function(String message) onFailed,
  }) async {
    if (_channelId != null || isDisposed) return;
    if (_isInRoom()) return onFailed(Errors.voiceRoomHasMicrophone);
    final run = ++_run;
    _channelId = channelId;
    _onRecorded = onRecorded;
    _onFailed = onFailed;
    _levels.clear();
    _item = const ChatVoiceRecordingItem(isBusy: true);
    notifyListeners();
    VoiceMessageRecorder? recorder;
    String? failure;
    try {
      recorder = _newRecorder();
      if (!await recorder.hasPermission()) {
        failure = Errors.voiceMessageMicrophoneDenied(web: _web);
      } else if (run == _run) {
        _pausePlayback();
        await recorder.start();
      }
    } catch (e) {
      failure = Errors.message(e, 'record a voice message');
    }
    if (run != _run || failure != null) {
      unawaited(_letGo(recorder, cancel: failure == null));
      if (run == _run) {
        _reset();
        onFailed(failure!);
      }
      return;
    }
    _recorder = recorder;
    _startedAt = _now();
    _subscriptions.addAll([
      recorder!.levels.listen(_onLevel),
      recorder.interrupted.listen((_) => unawaited(finish())),
    ]);
    _item = const ChatVoiceRecordingItem();
    notifyListeners();
  }

  void _onLevel(double level) {
    _levels.add(level);
    _item = ChatVoiceRecordingItem(
      elapsed: _now().difference(_startedAt!),
      level: level,
    );
    notifyListeners();
  }

  /// Stops recording and hands it over. Returns whether there was anything:
  /// false when nothing was being recorded, the microphone was still
  /// starting, or the recording came out empty.
  Future<bool> finish() {
    if (_channelId == null) return Future.value(false);
    if (_recorder == null) return discard().then((_) => false);
    return _finishing ??= _finish();
  }

  Future<bool> _finish() async {
    final recorder = _recorder!;
    final startedAt = _startedAt!;
    final elapsed = _now().difference(startedAt);
    final onRecorded = _onRecorded!;
    final onFailed = _onFailed!;
    _unsubscribe();
    _item = ChatVoiceRecordingItem(elapsed: elapsed, isBusy: true);
    notifyListeners();
    VoiceMessageTake? take;
    String? failure;
    try {
      take = await recorder.stop();
    } catch (e) {
      failure = Errors.message(e, 'record a voice message');
    }
    unawaited(_letGo(recorder));
    final levels = barsOf(_levels);
    _reset();
    if (take == null) {
      onFailed(failure ?? Errors.voiceMessageEmpty);
      return false;
    }
    onRecorded((
      name: voiceMessageName(startedAt, take.extension),
      mime: take.mime,
      bytes: take.bytes,
      voice: ChatVoiceItem(duration: elapsed, levels: levels),
    ));
    return true;
  }

  /// Stops recording and throws the recording away. One being finished is
  /// already handed over.
  Future<void> discard() async {
    if (_channelId == null || _finishing != null) return;
    _run++;
    final recorder = _recorder;
    _unsubscribe();
    _reset();
    await _letGo(recorder, cancel: true);
  }

  /// [levels] as a message's waveform: at most [ChatVoiceItem.maxLevels]
  /// bars, each the average of its share, the loudest of them full height.
  static List<double> barsOf(List<double> levels) {
    final count = math.min(levels.length, ChatVoiceItem.maxLevels);
    final bars = [
      for (var bar = 0; bar < count; bar++)
        _average(
          levels.sublist(
            bar * levels.length ~/ count,
            (bar + 1) * levels.length ~/ count,
          ),
        ),
    ];
    final loudest = bars.fold(0.0, math.max);
    return loudest == 0 ? bars : [for (final bar in bars) bar / loudest];
  }

  static double _average(List<double> levels) =>
      levels.reduce((a, b) => a + b) / levels.length;

  static Future<void> _letGo(
    VoiceMessageRecorder? recorder, {
    bool cancel = false,
  }) async {
    if (recorder == null) return;
    try {
      if (cancel) await recorder.cancel();
      await recorder.dispose();
    } catch (e) {
      debugPrint('[chat_voice_recorder_controller] letting go: $e');
    }
  }

  void _unsubscribe() {
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _subscriptions.clear();
  }

  void _reset() {
    _channelId = null;
    _item = null;
    _recorder = null;
    _finishing = null;
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(finish());
    super.dispose();
  }
}
