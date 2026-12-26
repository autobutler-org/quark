import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _switch = ValueKey('settings_backup_reminder');

/// The Settings switch for backup reminders on this phone (#5572).
void main() {
  testBothViewports('shows the switch and reports a flip', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      BackupReminderSetting(enabled: true, onChanged: changes.add),
      size: size,
    );

    expect(find.text('Backup reminders'), findsOneWidget);
    expect(find.text('After 7 days without a phone backup.'), findsOneWidget);
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isTrue);

    await tester.tap(find.byKey(_switch));
    await tester.pump();

    expect(changes, [false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a null onChanged disables the switch', (tester) async {
    await pumpAt(tester, const BackupReminderSetting(enabled: false));

    expect(tester.widget<SettingsRow>(find.byKey(_switch)).onChanged, isNull);
  });
}
