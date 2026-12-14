import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// #4151: System's Health and Storage describe the device and offer a member
/// nothing to do, so the drawer offers System to admins only. #4152: the
/// Users row is gone for everyone; people are System's People tab. #4213:
/// System is Quark admin now, with an icon of its own.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = AppSettings.instance;
  const admin = ValueKey('drawer_admin');
  const users = ValueKey('drawer_users');

  setUpAll(mockSecureStorage);

  tearDown(() => settings.isAdmin.value = false);

  Future<void> pumpDrawer(WidgetTester tester) async {
    final unread = ChatUnreadController(
      listChannels: () async => const [],
      events: const Stream.empty(),
    );
    addTearDown(unread.dispose);
    // Tall enough that every row is built, Manage's included.
    setViewport(tester, const Size(1280, 1600));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: AppDrawer(
            activeSection: QuarkDrawerSection.files,
            unread: unread,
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
}
