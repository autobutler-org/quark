import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/authenticated_service.dart';
import 'package:quark/widgets/layout/app_drawer.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// #4152: the Users row is gone for everyone. #5166: so is Quark admin (once
/// System, #4213); both are sections of Settings.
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

  // #5166: Quark admin is part of Settings, so nobody has a row for it.
  for (final isAdmin in [false, true]) {
    testWidgets('offers ${isAdmin ? 'an admin' : 'a member'} Settings and no '
        'Quark admin or Users row', (tester) async {
      settings.isAdmin.value = isAdmin;

      await pumpDrawer(tester);

      expect(find.byKey(admin), findsNothing);
      expect(find.text('Quark admin'), findsNothing);
      expect(find.byKey(users), findsNothing);
      expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
    });
  }

  // #5327: backup status is in Settings' Storage section, not the drawer.
  testWidgets('opens without asking for the backup status', (tester) async {
    final requests = <Uri>[];
    sharedHttpClientFactory = () => MockClient((request) async {
      requests.add(request.url);
      return http.Response('{}', 200);
    });
    addTearDown(() => sharedHttpClientFactory = buildLocalTrustHttpClient);
    SharedPreferences.setMockInitialValues({});
    await settings.load();
    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-token');
    addTearDown(() => settings.removeHost(0));
    settings.isAdmin.value = true;

    await pumpDrawer(tester);

    expect(find.byKey(const ValueKey('drawer_settings')), findsOneWidget);
    expect(
      requests.map((uri) => uri.path),
      isNot(contains(endsWith('/protection'))),
    );
  });
}
