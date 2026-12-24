import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  test('label formats unnamed and named guests clearly', () {
    expect(GuestUploadBadge.label(), 'Added by a guest');
    expect(GuestUploadBadge.label('   '), 'Added by a guest');
    expect(
      GuestUploadBadge.label('Aunt Linda'),
      'Added by a guest (Aunt Linda)',
    );
  });

  testWidgets('renders Guest badge with tooltip attribution', (tester) async {
    await pumpAt(
      tester,
      const GuestUploadBadge(guestName: 'Aunt Linda'),
      size: narrowViewport,
    );

    expect(find.text('Guest'), findsOneWidget);
    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(tooltip.message, 'Added by a guest (Aunt Linda)');
  });
}
