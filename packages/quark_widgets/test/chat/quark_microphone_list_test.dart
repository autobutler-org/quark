import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The microphones a voice room can use (#5986).
void main() {
  Finder key(String value) => find.byKey(ValueKey(value));
  Widget list(List<String?> picked, {String? selectedId}) =>
      QuarkMicrophoneList(
        microphones: const [
          ChatMicrophoneItem(id: 'usb', name: 'USB Headset'),
          ChatMicrophoneItem(
            id: 'cam',
            name: 'A webcam with a very long name for its microphone',
          ),
        ],
        selectedId: selectedId,
        onSelected: picked.add,
      );

  testBothViewports('marks the one in use and picks another', (
    tester,
    size,
  ) async {
    final picked = <String?>[];
    for (final (id, row) in [(null, 'default'), ('usb', 'usb')]) {
      await pumpInSheet(tester, list(picked, selectedId: id), size: size);
      expect(find.text('System default'), findsOneWidget);
      expect(find.byIcon(QuarkIcons.check), findsOneWidget);
      expect(
        find.descendant(
          of: key('microphone_$row'),
          matching: find.byIcon(QuarkIcons.check),
        ),
        findsOneWidget,
      );
    }
    await tester.tap(key('microphone_default'));
    await tester.tap(key('microphone_cam'));
    expect(picked, [null, 'cam']);
    await expectHoldsTogether(tester, size);
  });

  testWidgets('a screen reader hears which one is in use', (tester) async {
    final handle = tester.ensureSemantics();
    await pumpAt(tester, list([], selectedId: 'usb'));
    for (final (label, selected) in [
      ('System default', false),
      ('USB Headset', true),
    ]) {
      expect(
        tester.getSemantics(find.text(label)),
        isSemantics(label: label, isSelected: selected, hasTapAction: true),
      );
    }
    handle.dispose();
  });
}
