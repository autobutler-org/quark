import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/phone_backup_offer_controller.dart';
import 'package:quark/models/phone_backup.dart';
import 'package:quark/utils/phone_backup_config.dart';
import 'package:quark/widgets/photos/phone_backup_offer_card.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_phone_backup.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// The card in Photos that turns phone backup on (#5571).
void main() {
  final card = find.byKey(const ValueKey('phone_backup_offer_card'));
  final enable = find.byKey(const ValueKey('phone_backup_offer_enable'));
  final dismiss = find.byKey(const ValueKey('welcome_card_dismiss'));
  late FakePhoneBackup backup;

  Future<void> pumpCard(
    WidgetTester tester, {
    Size size = const Size(360, 640),
  }) async {
    SharedPreferences.setMockInitialValues({});
    setViewport(tester, size);
    final controller = PhoneBackupOfferController(
      backup: backup,
      account: () => (key: 'quark-ada', home: '/users/ada'),
      accountChanges: ValueNotifier(0),
      signIns: ValueNotifier(0),
      isDemo: () => false,
      hasPhotosApp: () => true,
    )..start();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              PhoneBackupOfferCard(controller: controller),
              const Expanded(child: Placeholder()),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  setUp(() => backup = FakePhoneBackup());

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    testWidgets('offers backup at ${size.width}', (tester) async {
      await pumpCard(tester, size: size);

      expect(card, findsOneWidget);
      expect(find.text(PhoneBackupText.offerTitle), findsOneWidget);
      expect(find.text(PhoneBackupText.offerDetail), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('goes away once backup is on', (tester) async {
    await pumpCard(tester);

    await tester.tap(enable);
    await tester.pumpAndSettle();

    expect(backup.settings.enabled, isTrue);
    expect(card, findsNothing);
  });

  testWidgets('goes away once dismissed, leaving backup off', (tester) async {
    await pumpCard(tester);

    await tester.tap(dismiss);
    await tester.pumpAndSettle();

    expect(card, findsNothing);
    expect(backup.settings.enabled, isFalse);
  });

  testWidgets('says why backup stayed off', (tester) async {
    backup.access = PhoneBackupAccess.denied;
    await pumpCard(tester);

    await tester.tap(enable);
    await tester.pumpAndSettle();

    expect(find.text(PhoneBackupText.noAccess), findsOneWidget);
  });
}
