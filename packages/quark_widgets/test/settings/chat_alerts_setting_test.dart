import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _switch = ValueKey('settings_chat_do_not_disturb');
const _allow = ValueKey('settings_chat_alerts_allow');
const _blocked = ValueKey('settings_chat_alerts_blocked');

/// The Settings section for chat alerts (#2427).
void main() {
  testBothViewports('says when alerts arrive and reports a flip', (
    tester,
    size,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: ChatAlertsSetting(
          doNotDisturb: false,
          onDoNotDisturbChanged: changes.add,
        ),
      ),
      size: size,
    );

    expect(find.textContaining('never show the message'), findsOneWidget);
    expect(find.byKey(_allow), findsNothing);
    expect(find.byKey(_blocked), findsNothing);

    await tester.tap(find.byKey(_switch));
    await tester.pump();

    expect(changes, [true]);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'says what a closed app gets on this phone',
    (tester) async {
      await pumpAt(tester, const ChatAlertsSetting(doNotDisturb: false));

      expect(
        find.textContaining(switch (defaultTargetPlatform) {
          TargetPlatform.iOS => 'Arrive even when Quark is closed',
          TargetPlatform.android => 'Can be late while Quark is closed',
          _ => 'only the App Store version alerts',
        }),
        findsOneWidget,
      );
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.macOS,
    }),
  );

  testBothViewports('reports a flip of Hide names', (tester, size) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: ChatAlertsSetting(
          doNotDisturb: false,
          hideNames: true,
          onHideNamesChanged: changes.add,
        ),
      ),
      size: size,
    );

    await tester.tap(find.byKey(const ValueKey('settings_chat_hide_names')));
    expect(changes, [false]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('offers to ask the phone', (tester) async {
    var asks = 0;
    await pumpAt(
      tester,
      ChatAlertsSetting(doNotDisturb: false, onAllow: () => asks++),
    );

    await tester.tap(find.byKey(_allow));
    await tester.pump();

    expect(asks, 1);
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).onChanged, isNull);
  });

  testWidgets('says how to allow alerts once the phone refused, and shows '
      'an error', (tester) async {
    await pumpAt(
      tester,
      ChatAlertsSetting(
        doNotDisturb: true,
        blocked: true,
        onAllow: () {},
        error: "Couldn't save your settings.",
      ),
    );

    expect(find.byKey(_blocked), findsOneWidget);
    expect(find.byKey(_allow), findsNothing);
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isTrue);
    expect(find.text("Couldn't save your settings."), findsOneWidget);
  });

  testWidgets('hides phone-only copy when showPhoneAlerts is false', (
    tester,
  ) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      ChatAlertsSetting(
        doNotDisturb: false,
        showPhoneAlerts: false,
        blocked: true,
        onAllow: () {},
        onDoNotDisturbChanged: changes.add,
      ),
    );

    expect(
      find.byKey(const ValueKey('settings_chat_alerts_note')),
      findsNothing,
    );
    expect(find.byKey(_blocked), findsNothing);
    expect(find.byKey(_allow), findsNothing);
    expect(find.byKey(_switch), findsOneWidget);

    await tester.tap(find.byKey(_switch));
    await tester.pump();
    expect(changes, [true]);
  });
}
