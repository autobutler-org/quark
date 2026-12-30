import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The cameras a voice room can use (#5845).
void main() {
  testBothViewports('marks the one in use and picks another', (
    tester,
    size,
  ) async {
    final picked = <String>[];
    await pumpInSheet(
      tester,
      QuarkCameraList(
        cameras: const [
          (id: 'usb', name: 'USB camera'),
          (id: 'desk', name: 'A camera with a very long name of its own'),
        ],
        selectedId: 'usb',
        onSelected: picked.add,
      ),
      size: size,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('camera_usb')),
        matching: find.byIcon(QuarkIcons.check),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(QuarkIcons.check), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('camera_desk')));
    expect(picked, ['desk']);
    await expectHoldsTogether(tester, size);
  });
}
