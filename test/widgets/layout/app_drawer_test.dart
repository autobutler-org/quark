import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/data_protection_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/data_protection_service.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// #4151: System's Health and Storage describe the device and offer a member
/// nothing to do, so the drawer offers System to admins only. #4152: the
/// Users row is gone for everyone; people are System's People tab. #4213:
/// System is Quark admin now, with an icon of its own. #4447: every account
/// reads one line about its backups under the header.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettings.instance;
  const admin = ValueKey('drawer_admin');
  const users = ValueKey('drawer_users');

  setUpAll(mockSecureStorage);

  tearDown(() => settings.isAdmin.value = false);

  Future<void> pumpDrawer(
    WidgetTester tester, {
    Future<DataProtectionStatus> Function()? fetchProtection,
  }) async {
    final unread = ChatUnreadController(
      listChannels: () async => const [],
      events: const Stream.empty(),
    );
    addTearDown(unread.dispose);
    final protection = DataProtectionController(
      fetch:
          fetchProtection ??
          () async => throw const FormatException('no status in this test'),
      events: const Stream.empty(),
    );
    addTearDown(protection.dispose);
    // Tall enough that every row is built, Manage's included.
    setViewport(tester, const Size(1280, 1600));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: AppDrawer(
            activeSection: QuarkDrawerSection.files,
            unread: unread,
            protection: protection,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('offers a member no Quark admin row', (tester) async {
    settings.isAdmin.value = false;

    await pumpDrawer(tester);

    expect(find.byKey(admin), findsNothing);
    expect(find.text('Quark admin'), findsNothing);
    expect(find.byKey(users), findsNothing);
  });

  testWidgets('offers an admin the Quark admin row and no Users row', (
    tester,
  ) async {
    settings.isAdmin.value = true;

    await pumpDrawer(tester);

    expect(find.byKey(admin), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(admin),
        matching: find.text('Quark admin'),
      ),
      findsOneWidget,
    );
    // Not the chip glyph System wore (#4213).
    expect(
      find.descendant(
        of: find.byKey(admin),
        matching: find.byIcon(QuarkIcons.admin_panel_settings_outlined),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byKey(admin),
        matching: find.byIcon(QuarkIcons.memory),
      ),
      findsNothing,
    );
    expect(find.byKey(users), findsNothing);
  });

  const line = ValueKey('data_protection_summary_line');

  testWidgets('shows a member the backups line, not as a link', (tester) async {
    settings.isAdmin.value = false;

    await pumpDrawer(
      tester,
      fetchProtection: () async => DataProtectionStatus(
        level: 'protected',
        sentence: 'Every drive is on two backup drives.',
        action: DataProtectionAction.keepElsewhere,
        copies: 2,
        lastCheckedAt: DateTime.now(),
      ),
    );

    expect(find.text('Two copies. Last checked today.'), findsOneWidget);
    expect(tester.widget<ListTile>(find.byKey(line)).onTap, isNull);
  });

  testWidgets('lets an admin tap the backups line through', (tester) async {
    settings.isAdmin.value = true;

    await pumpDrawer(
      tester,
      fetchProtection: () async => const DataProtectionStatus(
        level: 'unprotected',
        sentence: 'Built-in storage is only on this Quark.',
        action: DataProtectionAction.assignBackupRole,
      ),
    );

    expect(find.text('Only on this Quark.'), findsOneWidget);
    expect(tester.widget<ListTile>(find.byKey(line)).onTap, isNotNull);
  });

  testWidgets('shows no backups line when the status does not load', (
    tester,
  ) async {
    await pumpDrawer(tester);

    expect(find.byKey(line), findsNothing);
  });
}
