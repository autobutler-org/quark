import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/chat/ask_for_chat_alerts.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/fake_chat_alerts.dart';

/// #2427: the question before the phone's own, when Chat opens.
void main() {
  late FakeChatAlerts fake;

  setUp(() => fake = FakeChatAlerts()..allowed = false);
  tearDown(() => fake.dispose());

  Future<void> open(WidgetTester tester) async {
    await fake.controller.start();
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => askForChatAlerts(context, fake.controller),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'says what a closed app gets on this phone, then asks the phone',
    (tester) async {
      await open(tester);
      expect(
        find.textContaining('even when the app is closed'),
        defaultTargetPlatform == TargetPlatform.iOS
            ? findsOneWidget
            : findsNothing,
      );
      expect(
        find.textContaining('turn on Instant chat alerts in Settings'),
        defaultTargetPlatform == TargetPlatform.android
            ? findsOneWidget
            : findsNothing,
      );

      expect(
        find.textContaining('only Quark from the App Store'),
        defaultTargetPlatform == TargetPlatform.macOS
            ? findsOneWidget
            : findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('chat_alerts_ask_confirm')));
      await tester.pumpAndSettle();

      expect(fake.asks, 1);
      expect(fake.controller.isAllowed, isTrue);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.macOS,
    }),
  );

  testWidgets('Not now is remembered and never reaches the phone', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('chat_alerts_ask_cancel')));
    await tester.pumpAndSettle();
    expect(fake.asks, 0);
    expect(fake.asked, isTrue);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Get chat alerts on this device?'), findsNothing);
  });

  testWidgets('asks nothing when the phone already allows alerts', (
    tester,
  ) async {
    fake.allowed = true;
    await open(tester);
    expect(find.text('Get chat alerts on this device?'), findsNothing);
  });
}
