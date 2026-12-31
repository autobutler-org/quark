import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:quark/services/chat_room_media.dart';

import '../test/support/voice_room_client.dart';

/// One person of several in a voice room, on whatever this runs on (#5980).
///
/// Each app and each browser page is one person, and all of them run this at
/// the same time against the Quark of `TestClients` in internal/voice, which
/// tells them when everyone has come to the same step. `make test/voice` runs
/// it all.
void main() {
  // Frames as in the app, or a picture that is ready would never be drawn and
  // the Quark never told its size.
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('everyone in a voice room hears everyone', (tester) async {
    final setup = await VoiceRoomClient.enter();
    final name = setup.name;
    try {
      await _everyoneHearsEveryone(tester, name, idle: setup.idle);
      await VoiceRoomClient.report(name);
    } catch (error, stack) {
      await VoiceRoomClient.report(name, problem: '$error\n$stack');
      rethrow;
    }
  }, timeout: const Timeout(Duration(hours: 1)));
}

Future<void> _everyoneHearsEveryone(
  WidgetTester tester,
  String name, {
  required Duration idle,
}) async {
  var me = VoiceRoomClient(name);
  Future<void> enter() async {
    me = VoiceRoomClient(name);
    await me.join();
    await me.talk();
  }

  final people = await me.everyoneAt('start');
  final others = [...people]..remove(name);
  await enter();
  await me.everyoneAt('talking');
  await me.hears(others);
  await me.everyoneAt('heard');

  for (final (what, off, on) in [
    (
      'muted',
      () async => me.media.setMicrophoneOn(false),
      () async => me.media.setMicrophoneOn(true),
    ),
    ('closed', () => me.media.closeMicrophone(), () => me.talk()),
  ]) {
    for (final quiet in people) {
      if (quiet == name) await off();
      await me.everyoneAt('$quiet $what');
      if (quiet != name) await me.stopsHearing(quiet);
      await me.hears([...others]..remove(quiet));
      await me.everyoneAt('$quiet $what, noticed');
      if (quiet == name) await on();
      await me.everyoneAt('$quiet $what, undone');
      await me.hears(others);
      await me.everyoneAt('$quiet $what, heard again');
    }
  }

  // Every browser moves to each other microphone it has, once talking and once
  // muted (#5986). The apps here have no microphone to move to.
  final microphones = await me.media.microphones();
  if (kIsWeb) expect(microphones.length, greaterThan(1));
  await me.everyoneAt('microphones');
  if (kIsWeb) {
    for (final id in [for (final m in microphones) m.id, null]) {
      await me.media.useMicrophone(id);
    }
  }
  await me.everyoneAt('switched');
  await me.hears(others);
  await me.everyoneAt('switched, heard');
  if (kIsWeb) {
    me.media.setMicrophoneOn(false);
    await me.media.useMicrophone(microphones.last.id);
    await expectLater(me.media.useMicrophone('none'), throwsA(anything));
  }
  await me.everyoneAt('switched muted');
  for (final other in others.where((name) => name.startsWith('web'))) {
    await me.stopsHearing(other);
  }
  await me.everyoneAt('switched muted, not heard');
  me.media.setMicrophoneOn(true);
  await me.hears(others);
  await me.everyoneAt('talking again, heard');

  await _everyoneSeesEveryone(tester, me, people);

  // Everyone leaves and comes back, one by one and then two at once, so that
  // one's stream takes the place of the other's. Always under a new identity,
  // as the app does. Half of them don't say they left, like an app whose
  // connection dropped.
  for (final (step, leaving) in [
    for (final one in people) {one},
    people.reversed.take(2).toSet(),
  ].indexed) {
    if (leaving.contains(name)) {
      me.expectNoDrop();
      await me.leave(tell: people.indexOf(name).isEven);
      await enter();
      await me.media.openCamera();
    }
    await me.everyoneAt('return $step');
    await me.hears(others);
    await me.show(tester, others);
    await me.sees(others);
    await me.everyoneAt('return $step, heard');
  }

  await Future<void>.delayed(idle);
  await me.hears(others);
  me.expectNoDrop();
  await me.sees(others);
  await me.everyoneAt('end');
  // Everyone is taken out (#6011), and is told that rather than of a drop.
  await me.isTakenOut();
  await tester.pumpWidget(const SizedBox());
  await me.leave();
}

/// Cameras (#5845), of people who are talking and stay heard throughout.
Future<void> _everyoneSeesEveryone(
  WidgetTester tester,
  VoiceRoomClient me,
  List<String> people,
) async {
  final others = [...people]..remove(me.name);
  await me.everyoneAt('cameras');
  final missed = {for (final other in others) other: await me.missedOf(other)};
  await me.media.openCamera();
  await me.everyoneAt('cameras on');
  // Nobody shows them yet, so nobody is sent them either.
  await me.isTold(others);
  await Future<void>.delayed(const Duration(seconds: 2));
  await me.stopsSeeing(others);
  await me.everyoneAt('cameras on, not sent');
  await me.show(tester, others);
  await me.sees(others);
  await me.everyoneAt('seen small');

  // One is shown large, and only they are sent large.
  final large = others.first;
  await me.show(tester, [large], size: VoiceRoomClient.large);
  await me.sees([large], height: 720);
  await me.stopsSeeing([...others]..remove(large));
  await me.everyoneAt('seen large');

  // Nobody is shown for longer than it takes the cameras to stop being sent,
  // and then everyone moves to each other camera, unseen. One that WebRTC can't
  // send has to be refused, and the one before goes on: Chrome's second made-up
  // camera is a depth camera, which gives it nothing on Linux.
  await me.show(tester, []);
  await me.stopsSeeing(others);
  await Future<void>.delayed(const Duration(seconds: 7));
  final cameras = await me.media.cameras();
  expect(cameras.length, greaterThan(1));
  // Everyone takes two turns, also an app, which has one other camera.
  for (final turn in [0, 1]) {
    final camera = cameras[1 + turn % (cameras.length - 1)];
    final before = me.media.cameraId;
    try {
      await me.media.useCamera(camera.id);
    } on ChatRoomCameraFailed {
      expect(me.media.cameraId, before);
    }
    await expectLater(me.media.useCamera('none'), throwsA(anything));
    await me.everyoneAt('other camera $turn');
    await me.show(tester, others);
    await me.sees(others);
    // Not just the picture that any new track gives.
    await Future<void>.delayed(const Duration(seconds: 3));
    await me.sees(others);
    await me.everyoneAt('other camera $turn, seen');
    await me.show(tester, []);
    await me.stopsSeeing(others);
  }
  expect(me.media.cameraId, cameras.last.id);
  await me.show(tester, others);
  await me.sees(others);
  await me.everyoneAt('other cameras, seen');

  for (final dark in people) {
    if (dark == me.name) await me.media.closeCamera();
    await me.everyoneAt('$dark dark');
    if (dark != me.name) {
      await until(
        () => !me.on.contains(dark),
        what: () => '${me.name} to be told that $dark is dark',
      );
      await me.stopsSeeing([dark]);
    }
    await me.sees([...others]..remove(dark));
    await me.everyoneAt('$dark dark, noticed');
    if (dark == me.name) await me.media.openCamera();
    await me.everyoneAt('$dark on again');
    await me.show(tester, others);
    await me.sees(others);
    await me.everyoneAt('$dark seen again');
  }

  await me.hears(others);
  for (final MapEntry(key: other, value: before) in missed.entries) {
    expect(
      await me.missedOf(other) - before,
      lessThan(48000 / 5),
      reason: '${me.name} heard $other break off, in samples of 48000 a second',
    );
  }
  await me.everyoneAt('cameras, still heard');
}
