import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';
import 'package:quark/services/kiosk_speaker.dart';

/// A native build's [KioskSpeaker]: on Linux, libmpv's live list of
/// audio outputs; elsewhere, and under `flutter test`, one that never guards.
KioskSpeaker createKioskSpeaker() =>
    Platform.isLinux && !Platform.environment.containsKey('FLUTTER_TEST')
    ? MpvKioskSpeaker()
    : UnguardedSpeaker();

/// Follows mpv's `audio-device-list`, which PipeWire updates as Bluetooth
/// sinks come and go, through a player that never loads a track.
class MpvKioskSpeaker implements KioskSpeaker {
  /// Starts watching the outputs at once, so the first press of play knows.
  MpvKioskSpeaker() {
    MediaKit.ensureInitialized();
    _watcher.stream.audioDevices.listen(
      (devices) => _output.value = speakerOutputOf(devices.map((d) => d.name)),
    );
  }

  late final _watcher = Player();
  final _output = ValueNotifier(SpeakerOutput.unguarded);
  Player? _chimer;

  @override
  ValueListenable<SpeakerOutput> get output => _output;

  @override
  Future<void> chime() async {
    // FFmpeg's sine source: no asset to ship.
    final chimer = _chimer ??= Player();
    await chimer.open(Media('av://lavfi:sine=frequency=880:duration=1'));
  }
}
