import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/voice_memo_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_voice_memo_recorder.dart';

/// #4930: Files' Record action asks for the microphone, explains a refusal
/// with a way forward, and saves the memo into the folder being viewed,
/// named with the date and time.
void main() {
  late FakeRecorder recorder;
  late List<(String, List<String>, bool)> uploads;
  Object? uploadError;
  var clock = DateTime(2026, 12, 16, 14, 5, 9);

  setUp(() {
    recorder = FakeRecorder();
    uploads = [];
    uploadError = null;
    clock = DateTime(2026, 12, 16, 14, 5, 9);
  });

  VoiceMemoController build({bool web = false, String extension = 'm4a'}) =>
      VoiceMemoController(
        folder: '/Memos',
        recorder: recorder,
        extension: extension,
        web: web,
        now: () => clock,
        upload: (folder, files, {keepBoth = false}) async {
          if (uploadError != null) throw uploadError!;
          uploads.add((folder, [for (final f in files) f.filename!], keepBoth));
          return ['Memos/${files.single.filename}'];
        },
      );

  test('starts recording once the microphone is allowed', () async {
    final controller = build();
    await controller.start();

    expect(recorder.calls, ['permission', 'start']);
    expect(controller.status, VoiceMemoRecorderStatus.recording);
    controller.dispose();
  });

  test('a refusal explains how to allow the microphone on a phone', () async {
    recorder.granted = false;
    final controller = build();
    await controller.start();

    expect(controller.status, VoiceMemoRecorderStatus.blocked);
    expect(controller.message, Errors.microphoneDenied(web: false));
    expect(controller.message, contains('Settings'));
    expect(recorder.calls, ['permission']);
    controller.dispose();
  });

  // #5943
  test('in a voice room it says why not, until you leave', () async {
    var inRoom = true;
    final controller = VoiceMemoController(
      folder: '/Memos',
      recorder: recorder,
      extension: 'm4a',
      isInRoom: () => inRoom,
    );
    await controller.start();
    expect(controller.status, VoiceMemoRecorderStatus.blocked);
    expect(controller.message, Errors.voiceRoomHasMicrophone);
    expect(recorder.calls, isEmpty);

    inRoom = false;
    await controller.start();
    expect(controller.status, VoiceMemoRecorderStatus.recording);
    controller.dispose();
  });

  test('a refusal in a browser points at the address bar', () async {
    recorder.granted = false;
    final controller = build(web: true);
    await controller.start();

    expect(controller.message, Errors.microphoneDenied(web: true));
    expect(controller.message, contains('web address'));
    controller.dispose();
  });

  test('Try again after allowing it starts recording', () async {
    recorder.granted = false;
    final controller = build();
    await controller.start();
    recorder.granted = true;
    await controller.start();

    expect(controller.status, VoiceMemoRecorderStatus.recording);
    expect(controller.message, isNull);
    controller.dispose();
  });

  test('a recorder that fails to start says so without the error', () async {
    recorder.startError = Exception('AVAudioSession error -50');
    final controller = build();
    await controller.start();

    expect(controller.status, VoiceMemoRecorderStatus.blocked);
    expect(controller.message, Errors.message(Exception(), 'start recording'));
    expect(controller.message, isNot(contains('AVAudioSession')));
    controller.dispose();
  });

  test('stop saves the memo into the folder, named for when it began, '
      'keeping both on a clash', () async {
    final controller = build();
    await controller.start();
    clock = clock.add(const Duration(minutes: 2));
    final landed = await controller.stop();

    expect(recorder.stoppedAs, 'Voice memo 2026-12-16 14-05-09.m4a');
    final (folder, names, keepBoth) = uploads.single;
    expect(folder, '/Memos');
    expect(names, ['Voice memo 2026-12-16 14-05-09.m4a']);
    expect(keepBoth, isTrue);
    expect(landed, 'Memos/Voice memo 2026-12-16 14-05-09.m4a');
    expect(recorder.released, 1);
    controller.dispose();
    // Saved, so nothing is left to throw away.
    await pumpEventQueue();
    expect(recorder.calls, isNot(contains('cancel')));
  });

  test('a web memo is a wav', () async {
    final controller = build(web: true, extension: 'wav');
    await controller.start();
    await controller.stop();

    expect(uploads.single.$2, ['Voice memo 2026-12-16 14-05-09.wav']);
    controller.dispose();
  });

  test('a failed upload explains, and frees the recording', () async {
    uploadError = ApiException(500, 'upload');
    final controller = build();
    await controller.start();
    final landed = await controller.stop();

    expect(landed, isNull);
    expect(controller.status, VoiceMemoRecorderStatus.blocked);
    expect(
      controller.message,
      Errors.upload(ApiException(500, ''), 'save the voice memo'),
    );
    expect(recorder.released, 1);
    controller.dispose();
  });

  test('an empty recording saves nothing', () async {
    recorder.empty = true;
    final controller = build();
    await controller.start();
    final landed = await controller.stop();

    expect(landed, isNull);
    expect(uploads, isEmpty);
    expect(controller.message, Errors.voiceMemoEmpty);
    controller.dispose();
  });

  test('the time recorded ticks while recording', () async {
    final controller = VoiceMemoController(
      folder: '/Memos',
      recorder: recorder,
      extension: 'm4a',
      now: () => clock,
      tick: const Duration(milliseconds: 1),
      upload: (folder, files, {keepBoth = false}) async => const [],
    );
    await controller.start();
    clock = clock.add(const Duration(seconds: 42));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(controller.elapsed, const Duration(seconds: 42));
    controller.dispose();
  });

  test('discard throws the recording away', () async {
    final controller = build();
    await controller.start();
    await controller.discard();

    expect(recorder.calls, ['permission', 'start', 'cancel']);
    expect(uploads, isEmpty);
    controller.dispose();
  });

  test(
    'closing mid-recording throws it away and frees the microphone',
    () async {
      final controller = build();
      await controller.start();
      controller.dispose();
      await pumpEventQueue();

      expect(recorder.calls, ['permission', 'start', 'cancel', 'dispose']);
    },
  );
}
