import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Covers [BluetoothSpeakerCard]: connected and off badges, battery, the
/// Test sound and Forget callbacks, busy and error states, and narrow and
/// wide layout.
void main() {
  const connected = BluetoothSpeakerItem(
    id: 'AA:BB',
    name: 'Kitchen Speaker',
    connected: true,
    battery: 80,
  );

  testBothViewports('shows name, Connected and battery', (tester, size) async {
    await pumpAt(
      tester,
      const BluetoothSpeakerCard(speaker: connected),
      size: size,
    );
    expect(find.text('Kitchen Speaker'), findsOneWidget);
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('80% battery'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an off speaker says Off, has no battery, cannot test', (
    tester,
  ) async {
    var tested = 0;
    await pumpAt(
      tester,
      BluetoothSpeakerCard(
        speaker: const BluetoothSpeakerItem(
          id: 'AA:BB',
          name: 'Kitchen Speaker',
        ),
        onTestSound: () => tested++,
      ),
    );
    expect(find.text('Off'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('bluetooth_speaker_battery')),
      findsNothing,
    );
    await tester.tap(
      find.byKey(const ValueKey('bluetooth_speaker_test_sound')),
    );
    expect(tested, 0);
  });

  testWidgets('Test sound and Forget call back', (tester) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      BluetoothSpeakerCard(
        speaker: connected,
        onTestSound: () => calls.add('test'),
        onForget: () => calls.add('forget'),
      ),
    );
    await tester.tap(
      find.byKey(const ValueKey('bluetooth_speaker_test_sound')),
    );
    await tester.tap(find.byKey(const ValueKey('bluetooth_speaker_forget')));
    expect(calls, ['test', 'forget']);
  });

  testWidgets('busy disables the buttons and shows the error', (tester) async {
    final calls = <String>[];
    await pumpAt(
      tester,
      BluetoothSpeakerCard(
        speaker: connected,
        isBusy: true,
        error: "Couldn't play the test sound.",
        onTestSound: () => calls.add('test'),
        onForget: () => calls.add('forget'),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('bluetooth_speaker_forget')));
    expect(calls, isEmpty);
    expect(
      find.byKey(const ValueKey('bluetooth_speaker_busy')),
      findsOneWidget,
    );
    expect(find.text("Couldn't play the test sound."), findsOneWidget);
  });
}
