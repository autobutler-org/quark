import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _switch = ValueKey('settings_look_back');

/// The Settings switch for the look-back in Photos (#3497).
void main() {
  testBothViewports('shows the switch and reports a flip', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: LookBackSetting(enabled: true, onChanged: changes.add),
      ),
      size: size,
    );

    expect(
      find.text('Show photos from this day in earlier years'),
      findsOneWidget,
    );
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isTrue);

    await tester.tap(find.byKey(_switch));
    await tester.pump();

    expect(changes, [false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a null onChanged disables the switch', (tester) async {
    await pumpAt(tester, const LookBackSetting(enabled: false));

    expect(tester.widget<SettingsRow>(find.byKey(_switch)).onChanged, isNull);
  });
}
