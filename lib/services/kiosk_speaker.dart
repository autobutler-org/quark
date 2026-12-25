import 'package:flutter/foundation.dart';

export 'package:quark/services/kiosk_speaker_io.dart'
    if (dart.library.js_interop) 'package:quark/services/kiosk_speaker_web.dart';

/// What a display kiosk's audio would play through (#5466).
enum SpeakerOutput {
  /// Not a display kiosk: play wherever the system sends audio.
  unguarded,

  /// A kiosk with a Bluetooth speaker connected.
  connected,

  /// A kiosk with no speaker connected, whose audio would go nowhere.
  none,
}

/// Reads [deviceNames], the audio outputs libmpv lists, as a
/// [SpeakerOutput]. A PipeWire Bluetooth sink (`bluez_output.*`) is a
/// connected speaker. The `quark-silent` sink exists only on a NixOS display
/// kiosk (`nix/modules/desktop.nix`), where streams park while no speaker is
/// connected, so it alone means none. Anything else is an ordinary device.
SpeakerOutput speakerOutputOf(Iterable<String> deviceNames) {
  if (deviceNames.any((name) => name.contains('bluez_output'))) {
    return SpeakerOutput.connected;
  }
  if (deviceNames.any((name) => name.contains('quark-silent'))) {
    return SpeakerOutput.none;
  }
  return SpeakerOutput.unguarded;
}

/// The display kiosk's Bluetooth speaker, as the music player sees it
/// (#5466): whether one is connected, and the 1-second test chime an admin
/// asks for from Settings.
abstract class KioskSpeaker {
  /// What audio would play through now; follows speakers coming and going.
  ValueListenable<SpeakerOutput> get output;

  /// Plays the 1-second test chime on the speaker.
  Future<void> chime();
}

/// A [KioskSpeaker] for a device that is never a kiosk.
class UnguardedSpeaker implements KioskSpeaker {
  /// A speaker that never guards and has no chime.
  UnguardedSpeaker();

  @override
  final ValueListenable<SpeakerOutput> output = ValueNotifier(
    SpeakerOutput.unguarded,
  );

  @override
  Future<void> chime() async {}
}
