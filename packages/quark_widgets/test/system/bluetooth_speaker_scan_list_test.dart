import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Covers [BluetoothSpeakerScanList]: the pairing-mode hint, Find speakers,
/// scanning, found speakers with one-tap pairing, a pairing row, the empty
/// and error states, and narrow and wide layout.
void main() {
  const speakers = [
    BluetoothSpeakerItem(id: 'A1', name: 'Kitchen Speaker'),
    BluetoothSpeakerItem(id: 'B2', name: 'JBL Flip 6'),
  ];

  testBothViewports('lists found speakers under the hint', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const BluetoothSpeakerScanList(speakers: speakers, isScanning: true),
      size: size,
    );
    expect(find.textContaining('hold its Bluetooth button'), findsOneWidget);
    expect(find.text('Kitchen Speaker'), findsOneWidget);
    expect(find.text('JBL Flip 6'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('bluetooth_scan_scanning')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Find speakers and a tap on a speaker call back', (tester) async {
    var finds = 0;
    final paired = <BluetoothSpeakerItem>[];
    await pumpAt(
      tester,
      BluetoothSpeakerScanList(
        speakers: speakers,
        onFindSpeakers: () => finds++,
        onPair: paired.add,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('bluetooth_scan_find')));
    await tester.tap(find.byKey(const ValueKey('bluetooth_scan_speaker_B2')));
    expect(finds, 1);
    expect(paired, [speakers[1]]);
  });

  testWidgets('scanning disables Find speakers', (tester) async {
    var finds = 0;
    await pumpAt(
      tester,
      BluetoothSpeakerScanList(
        speakers: const [],
        isScanning: true,
        onFindSpeakers: () => finds++,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('bluetooth_scan_find')));
    expect(finds, 0);
  });

  testWidgets('while pairing, rows are disabled and one shows a loader', (
    tester,
  ) async {
    final paired = <BluetoothSpeakerItem>[];
    await pumpAt(
      tester,
      BluetoothSpeakerScanList(
        speakers: speakers,
        pairingId: 'A1',
        onPair: paired.add,
      ),
    );
    expect(
      find.byKey(const ValueKey('bluetooth_scan_pairing_A1')),
      findsOneWidget,
    );
    expect(find.text('Pairing…'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bluetooth_scan_speaker_B2')));
    expect(paired, isEmpty);
  });

  testWidgets('an empty finished scan says nothing was found', (tester) async {
    await pumpAt(
      tester,
      const BluetoothSpeakerScanList(
        speakers: [],
        hasScanned: true,
        error: "Couldn't find speakers.",
      ),
    );
    expect(find.byKey(const ValueKey('bluetooth_scan_empty')), findsOneWidget);
    expect(find.text("Couldn't find speakers."), findsOneWidget);
  });

  testWidgets('before a scan, an empty list says nothing', (tester) async {
    await pumpAt(tester, const BluetoothSpeakerScanList(speakers: []));
    expect(find.byKey(const ValueKey('bluetooth_scan_empty')), findsNothing);
  });
}
