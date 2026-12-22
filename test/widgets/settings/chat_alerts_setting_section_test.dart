import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/settings/chat_alerts_setting_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_alerts.dart';

/// #2427: the Chat alerts section of Settings.
void main() {
  late FakeChatAlerts fake;

  setUp(() => fake = FakeChatAlerts());
  tearDown(() => fake.dispose());

  Future<void> pump(WidgetTester tester) async {
    await fake.controller.start();
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: ChatAlertsSettingSection(controller: fake.controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('Do Not Disturb saves to the account', (tester) async {
    await pump(tester);
    await tester.tap(
      find.byKey(const ValueKey('settings_chat_do_not_disturb')),
    );
    await tester.pumpAndSettle();
    expect(fake.settings['chatDoNotDisturb'], isTrue);
  });

  testWidgets('offers to allow alerts, and says so when the phone refuses', (
    tester,
  ) async {
    fake
      ..allowed = false
      ..allowsWhenAsked = false;
    await pump(tester);
    await tester.tap(find.byKey(const ValueKey('settings_chat_alerts_allow')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('settings_chat_alerts_blocked')),
      findsOneWidget,
    );
  });
}
