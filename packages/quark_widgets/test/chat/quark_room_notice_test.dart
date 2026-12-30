import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:material_ui/material_ui.dart';

import '../support/pump.dart';

/// The line in place of the button into a voice room (#5940).
void main() {
  testBothViewports('shows the whole sentence', (tester, size) async {
    const message =
        "This browser can't encrypt voice, so you can't join from here. "
        'Update it, or use the Quark app on your phone or computer.';
    await pumpAt(
      tester,
      const Align(
        alignment: Alignment.topLeft,
        child: QuarkRoomNotice(message: message),
      ),
      size: size,
    );
    expect(find.byKey(const ValueKey('room_notice')), findsOneWidget);
    final text = tester.renderObject<RenderBox>(find.text(message));
    expect(text.size.height, greaterThan(size == narrowViewport ? 20 : 10));
    expect(tester.widget<Text>(find.text(message)).maxLines, isNull);
    expect(tester.takeException(), isNull);
  });
}
