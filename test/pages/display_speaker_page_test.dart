import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/display_speaker_controller.dart';
import 'package:quark/models/bluetooth_status.dart';
import 'package:quark/pages/display_speaker_page.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Covers [DisplaySpeakerPage] (#5466): the paired speaker card, the chime
/// question after a pairing, and the notice on a Quark with no Bluetooth.
void main() {
  const kitchen = BluetoothDevice(
    address: 'AA:BB:CC:DD:EE:01',
    name: 'Kitchen Speaker',
    paired: true,
    connected: true,
    battery: 80,
  );
  const jbl = BluetoothDevice(address: '11:22:33:44:55:66', name: 'JBL Flip 6');

  Future<void> pumpPage(
    WidgetTester tester,
    DisplaySpeakerController controller,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: DisplaySpeakerPage(controller: controller),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('shows the paired speaker and the speakers found', (
    tester,
  ) async {
    final controller = DisplaySpeakerController(
      getStatus: () async =>
          const BluetoothStatus(available: true, devices: [kitchen, jbl]),
    );
    addTearDown(controller.dispose);
    await pumpPage(tester, controller);

    expect(find.byType(BluetoothSpeakerCard), findsOneWidget);
    expect(find.text('Connected'), findsOneWidget);
    expect(find.text('80% battery'), findsOneWidget);
    expect(find.text('JBL Flip 6'), findsOneWidget);
  });

  testWidgets('pairing asks about the chime; No forgets the speaker', (
    tester,
  ) async {
    final forgotten = <String>[];
    var devices = const [jbl];
    final controller = DisplaySpeakerController(
      getStatus: () async => BluetoothStatus(available: true, devices: devices),
      pair: (_) async => devices = const [
        BluetoothDevice(
          address: '11:22:33:44:55:66',
          name: 'JBL Flip 6',
          paired: true,
          connected: true,
        ),
      ],
      chime: () async {},
      forget: (address) async {
        forgotten.add(address);
        devices = const [];
      },
    );
    addTearDown(controller.dispose);
    await pumpPage(tester, controller);

    await tester.tap(
      find.byKey(const ValueKey('bluetooth_scan_speaker_11:22:33:44:55:66')),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.text('Did you hear the chime from JBL Flip 6?'),
      findsOneWidget,
    );
    expect(find.byType(BluetoothSpeakerCard), findsNothing);

    await tester.tap(find.byKey(const ValueKey('speaker_chime_forget')));
    await tester.pump();
    await tester.pump();
    expect(forgotten, ['11:22:33:44:55:66']);
    expect(find.byType(SpeakerChimePrompt), findsNothing);
  });

  testWidgets('a Quark with no Bluetooth says so', (tester) async {
    final controller = DisplaySpeakerController(
      getStatus: () async =>
          const BluetoothStatus(available: false, reason: 'no_adapter'),
    );
    addTearDown(controller.dispose);
    await pumpPage(tester, controller);

    expect(
      find.byKey(const ValueKey('display_speaker_unavailable')),
      findsOneWidget,
    );
    expect(find.byType(BluetoothSpeakerScanList), findsNothing);
  });
}
