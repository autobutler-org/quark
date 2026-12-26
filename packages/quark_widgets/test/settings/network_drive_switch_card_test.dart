import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _switch = ValueKey('network_drive_switch');
const _state = ValueKey('network_drive_state');

/// The Settings card with the network drive's state and an admin's switch.
void main() {
  testBothViewports('an admin sees a switch and a flip is reported', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: NetworkDriveSwitchCard(enabled: false, onChanged: changes.add),
      ),
      size: size,
    );

    expect(find.text('Network drive'), findsOneWidget);
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isFalse);
    expect(find.byKey(_state), findsNothing);

    await tester.tap(find.byKey(_switch));
    await tester.pump();

    expect(changes, [true]);
    expect(tester.takeException(), isNull);
    await expectTapTargetGuidelines(tester);
  });

  testBothViewports('a member sees the state in words and no switch', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const SingleChildScrollView(
        child: NetworkDriveSwitchCard(enabled: false),
      ),
      size: size,
    );

    expect(find.byKey(_switch), findsNothing);
    expect(find.text('Turned off'), findsOneWidget);
    expect(
      find.textContaining('An admin of this Quark can turn the network drive'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a member is told when it is on', (tester) async {
    await pumpAt(tester, const NetworkDriveSwitchCard(enabled: true));

    expect(find.text('Turned on'), findsOneWidget);
  });

  testWidgets('the switch is locked while a change is saved', (tester) async {
    await pumpAt(
      tester,
      NetworkDriveSwitchCard(enabled: true, isWorking: true, onChanged: (_) {}),
    );

    expect(tester.widget<SettingsRow>(find.byKey(_switch)).onChanged, isNull);
  });

  testWidgets('loading shows a loader in place of the state', (tester) async {
    await pumpAt(
      tester,
      NetworkDriveSwitchCard(
        enabled: false,
        isLoading: true,
        onChanged: (_) {},
      ),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byKey(_switch), findsNothing);
    expect(find.byKey(_state), findsNothing);
  });

  testBothViewports('an error is shown with a retry', (tester, size) async {
    var retries = 0;
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: NetworkDriveSwitchCard(
          enabled: false,
          error: "Couldn't load the network drive settings.",
          onRetry: () => retries++,
        ),
      ),
      size: size,
    );

    expect(
      find.text("Couldn't load the network drive settings."),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('network_drive_switch_retry')));
    expect(retries, 1);
    expect(tester.takeException(), isNull);
  });
}
