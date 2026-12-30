import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/voice_room_client.dart';

/// One person of several in a voice room, on whatever this runs on (#5980).
///
/// Each app and each browser page is one person, and all of them run this at
/// the same time against the Quark of `TestClients` in internal/voice, which
/// tells them when everyone has come to the same step. `make test/voice` runs
/// it all.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('everyone in a voice room hears everyone', (tester) async {
    final setup = await VoiceRoomClient.enter();
    final name = setup.name;
    try {
      await _everyoneHearsEveryone(name, idle: setup.idle);
      await VoiceRoomClient.report(name);
    } catch (error, stack) {
      await VoiceRoomClient.report(name, problem: '$error\n$stack');
      rethrow;
    }
  }, timeout: const Timeout(Duration(hours: 1)));
}

Future<void> _everyoneHearsEveryone(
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
    }
    await me.everyoneAt('return $step');
    await me.hears(others);
    await me.everyoneAt('return $step, heard');
  }

  await Future<void>.delayed(idle);
  await me.hears(others);
  me.expectNoDrop();
  await me.everyoneAt('end');
  await me.leave();
}
