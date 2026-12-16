import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _switch = ValueKey('settings_calendar_alerts');

/// The Settings switch for calendar alerts on this phone (#4845).
void main() {
  testBothViewports('shows the switch and reports a flip', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: CalendarAlertsSetting(enabled: true, onChanged: changes.add),
      ),
      size: size,
    );

    expect(find.text('Alert me on this phone'), findsOneWidget);
    expect(find.textContaining('even when the app is closed'), findsOneWidget);
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isTrue);

    await tester.tap(find.byKey(_switch));
    await tester.pump();

    expect(changes, [false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says how to allow notifications when the phone blocks them', (
    tester,
  ) async {
    await pumpAt(
      tester,
      CalendarAlertsSetting(enabled: true, blocked: true, onChanged: (_) {}),
    );

    expect(
      find.textContaining("allow notifications for Quark in your phone's"),
      findsOneWidget,
    );
  });

  testWidgets('a null onChanged disables the switch', (tester) async {
    await pumpAt(tester, const CalendarAlertsSetting(enabled: false));

    expect(tester.widget<SettingsRow>(find.byKey(_switch)).onChanged, isNull);
  });
}
