import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/kiosk_speaker.dart';

void main() {
  test('a Bluetooth sink is a connected speaker', () {
    expect(
      speakerOutputOf(['pipewire/quark-silent', 'pipewire/bluez_output.AA']),
      SpeakerOutput.connected,
    );
  });

  test("only the kiosk's silent sink means no speaker", () {
    expect(
      speakerOutputOf(['auto', 'pipewire/quark-silent']),
      SpeakerOutput.none,
    );
  });

  test('any other device is never guarded', () {
    expect(
      speakerOutputOf(['auto', 'pulse/alsa_output.pci']),
      SpeakerOutput.unguarded,
    );
    expect(speakerOutputOf(const []), SpeakerOutput.unguarded);
  });
}
