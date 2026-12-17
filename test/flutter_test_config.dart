import 'dart:async';

import 'package:quark/services/music_engine.dart';

import 'support/fake_music_engine.dart';

/// Runs before every test file in the app suite. The music player's engine
/// is libmpv or the browser's audio element, neither of which a test has,
/// so any test that ends up playing a track gets a [FakeMusicEngine]
/// (#4766). A test that wants to look at the engine makes its own.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  MusicEngine.create = FakeMusicEngine.new;
  await testMain();
}
