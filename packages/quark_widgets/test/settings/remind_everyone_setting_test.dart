import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _switch = ValueKey('settings_remind_everyone');

/// The Settings switch for being reminded of everyone's events (#4857).
void main() {
  testBothViewports('shows the switch and reports a flip', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: RemindEveryoneSetting(enabled: false, onChanged: changes.add),
      ),
      size: size,
    );

    expect(
      find.text("Also remind me about everyone else's events"),
      findsOneWidget,
    );
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isFalse);

    await tester.tap(find.byKey(_switch));
    await tester.pump();

    expect(changes, [true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a null onChanged disables the switch', (tester) async {
    await pumpAt(tester, const RemindEveryoneSetting(enabled: true));

    expect(tester.widget<SettingsRow>(find.byKey(_switch)).onChanged, isNull);
  });
}
