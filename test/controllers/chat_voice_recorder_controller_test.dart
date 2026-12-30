import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_voice_recorder_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_voice_message_recorder.dart';

/// Recording a chat voice message (#5837): however it ends, short of
/// Discard, the recording is handed over.
void main() {
  late FakeVoiceMessageRecorder recorder;
  late DateTime clock;
  late int paused;
  late List<RecordedVoiceMessage> recorded;
  late List<String> failures;

  setUp(() {
    recorder = FakeVoiceMessageRecorder();
    clock = DateTime(2026, 12, 28, 9, 5, 7);
    paused = 0;
    recorded = [];
    failures = [];
  });

  ChatVoiceRecorderController build() => ChatVoiceRecorderController(
    newRecorder: () => recorder,
    isSupported: true,
    pausePlayback: () => paused++,
    now: () => clock,
  );

  Future<void> start(ChatVoiceRecorderController c, {int channel = 1}) =>
      c.start(channel, onRecorded: recorded.add, onFailed: failures.add);

  void hear(double level) {
    clock = clock.add(const Duration(seconds: 1));
    recorder.hear(level);
  }

  test('records, pausing playback, and hands over a named message', () async {
    final c = build();
    final starting = start(c);
    expect(c.itemFor(1)!.isBusy, isTrue);
    await starting;
    expect(paused, 1);
    expect(c.itemFor(2), isNull);

    hear(0.25);
    hear(0.5);
    expect(c.itemFor(1)!.elapsed, const Duration(seconds: 2));
    expect(c.itemFor(1)!.level, 0.5);

    expect(await c.finish(), isTrue);
    expect(c.itemFor(1), isNull);
    final message = recorded.single;
    expect(message.name, 'Voice message 2026-12-28 09-05-07.m4a');
    expect(message.mime, 'audio/mp4');
    expect(
      message.voice,
      const ChatVoiceItem(duration: Duration(seconds: 2), levels: [0.5, 1]),
    );
    expect(recorder.calls, ['permission', 'start', 'stop', 'dispose']);
    c.dispose();
  });

  test('discard hands over nothing', () async {
    final c = build();
    await start(c);
    await c.discard();

    expect(c.itemFor(1), isNull);
    expect(recorder.calls.sublist(2), ['cancel', 'dispose']);
    c.dispose();
    await pumpEventQueue();
    expect(recorded, isEmpty);
  });

  test('a refused microphone says how to allow it', () async {
    recorder.granted = false;
    final c = build();
    await start(c);

    expect(failures, [Errors.voiceMessageMicrophoneDenied(web: false)]);
    expect(paused, 0);
    expect(c.itemFor(1), isNull);
    c.dispose();
  });

  // #5943
  test('in a voice room it says why not, and leaves the microphone', () async {
    var inRoom = true;
    final c = ChatVoiceRecorderController(
      newRecorder: () => recorder,
      isSupported: true,
      pausePlayback: () => paused++,
      isInRoom: () => inRoom,
    );
    await start(c);
    expect(failures, [Errors.voiceRoomHasMicrophone]);
    expect(recorder.calls, isEmpty);
    expect(paused, 0);
    expect(c.channelId, isNull);

    inRoom = false;
    await start(c);
    expect(c.channelId, 1);
    c.dispose();
  });

  test('a microphone that will not start says so', () async {
    recorder.startError = StateError('busy');
    final c = build();
    await start(c);

    expect(failures.single, contains("Couldn't record a voice message"));
    expect(c.channelId, isNull);
    c.dispose();
  });

  test('discarding while the microphone starts records nothing', () async {
    recorder.starting = Completer();
    final c = build();
    final starting = start(c);
    await pumpEventQueue();
    await c.discard();
    recorder.starting!.complete();
    await starting;
    await pumpEventQueue();

    expect(c.channelId, isNull);
    expect(recorder.calls.sublist(2), ['cancel', 'dispose']);
    expect(recorded, isEmpty);
    expect(failures, isEmpty);
    c.dispose();
  });

  test('a phone call keeps what was recorded', () async {
    final c = build();
    await start(c);
    hear(1);
    recorder.interrupt();
    await pumpEventQueue();

    expect(recorded.single.voice.duration, const Duration(seconds: 1));
    c.dispose();
  });

  test('leaving chat keeps what was recorded', () async {
    final c = build();
    await start(c);
    hear(1);
    c.dispose();
    await pumpEventQueue();

    expect(recorded, hasLength(1));
  });

  test('finishing twice hands it over once', () async {
    final c = build();
    await start(c);
    expect(await Future.wait([c.finish(), c.finish()]), [true, true]);
    expect(recorded, hasLength(1));
    c.dispose();
  });

  test('an empty recording says there is nothing to send', () async {
    recorder.take = null;
    final c = build();
    await start(c);

    expect(await c.finish(), isFalse);
    expect(failures, [Errors.voiceMessageEmpty]);
    c.dispose();
  });

  test('a long recording keeps 64 bars, the loudest full height', () {
    final bars = ChatVoiceRecorderController.barsOf([
      for (var i = 0; i < 1000; i++) i < 500 ? 0.2 : 0.4,
    ]);
    expect(bars, hasLength(ChatVoiceItem.maxLevels));
    expect(bars.first, closeTo(0.5, 0.001));
    expect(bars.last, 1);
    expect(ChatVoiceRecorderController.barsOf([]), isEmpty);
    expect(ChatVoiceRecorderController.barsOf([0, 0]), [0, 0]);
  });
}
