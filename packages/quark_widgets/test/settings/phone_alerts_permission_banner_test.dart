import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _allow = ValueKey('settings_phone_alerts_allow');
const _blocked = ValueKey('settings_phone_alerts_blocked');

/// #5469: unified OS notification permission banner for mobile Settings.
void main() {
  testBothViewports('offers Allow notifications button when not yet blocked', (
    tester,
    size,
  ) async {
    var asks = 0;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: PhoneAlertsPermissionBanner(
          blocked: false,
          onAllow: () => asks++,
        ),
      ),
      size: size,
    );

    expect(find.text('Allow phone notifications'), findsOneWidget);
    expect(find.byKey(_allow), findsOneWidget);
    expect(find.byKey(_blocked), findsNothing);

    await tester.tap(find.byKey(_allow));
    await tester.pump();
    expect(asks, 1);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('shows phone settings guidance when blocked', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(
        child: PhoneAlertsPermissionBanner(blocked: true),
      ),
      size: size,
    );

    expect(find.text('Phone notifications are off'), findsOneWidget);
    expect(find.byKey(_blocked), findsOneWidget);
    expect(find.byKey(_allow), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
