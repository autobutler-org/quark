import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The Photos banner for what is not on the Quark yet (#4452).
void main() {
  final banner = find.byKey(const ValueKey('phone_backup_pending_banner'));

  testBothViewports('reads its message', (tester, size) async {
    await pumpAt(
      tester,
      Column(
        children: [
          PhoneBackupPendingBanner(
            message: '1,240 not on the Quark yet',
            onTap: () {},
          ),
        ],
      ),
      size: size,
    );

    expect(banner, findsOneWidget);
    expect(find.text('1,240 not on the Quark yet'), findsOneWidget);
  });

  testWidgets('a tap calls back', (tester) async {
    var taps = 0;
    await pumpAt(
      tester,
      PhoneBackupPendingBanner(
        message: '3 not on the Quark yet',
        onTap: () => taps++,
      ),
    );

    await tester.tap(banner);

    expect(taps, 1);
  });
}
