import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/main.dart';
import 'package:quark/pages/calendar_page.dart';
import 'package:quark/pages/file_browser_page.dart';
import 'package:quark/pages/login_page.dart';
import 'package:quark/pages/music_page.dart';
import 'package:quark/pages/photos_page.dart';
import 'package:quark/pages/settings_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/auth_service.dart';
import 'package:quark/services/authenticated_service.dart';

import 'support/app_settings.dart';
import 'support/tap_target_guidelines.dart';
import 'support/unreachable_quark.dart';

/// Refuses every connection and remembers who asked for one.
class _NoNetwork extends UnreachableQuarkHttpOverrides {
  int clients = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    clients++;
    return super.createHttpClient(context);
  }
}

/// #5668: the whole app, offline, from the sign-in page through the demo and
/// back out.
void main() {
  final settings = AppSettings.instance;
  final banner = find.byKey(const ValueKey('demo_mode_banner'));
  final tryDemo = find.byKey(const ValueKey('login_try_demo'));

  /// Lets real work (assets, preferences) and frames both move on. Never
  /// `pumpAndSettle`: a page's loader may spin while its assets load.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  tearDown(() => settings.setDemoMode(false));

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('sign-in to demo, its apps, and back (${size.width})', (
      tester,
    ) async {
      final network = _NoNetwork();
      final prior = HttpOverrides.current;
      HttpOverrides.global = network;
      resetSharedHttpClient();
      addTearDown(() {
        HttpOverrides.global = prior;
        resetSharedHttpClient();
      });
      authStatusProbe = () async => const AuthStatus(setupComplete: true);
      addTearDown(() => authStatusProbe = AuthService.checkStatus);
      setViewport(tester, size);
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Quark', hostAddress: 'https://quark.local')],
      );
      await settings.acceptTerms();
      router.go(AppRoutes.login);

      await tester.pumpWidget(const QuarkApp());
      await settle(tester);
      expect(find.byType(LoginPage), findsOneWidget);
      expect(banner, findsNothing);

      await tester.ensureVisible(tryDemo);
      await tester.tap(tryDemo);
      final clientsBefore = network.clients;
      await settle(tester);

      expect(find.byType(FileBrowserPage), findsOneWidget);
      expect(find.text('Notes'), findsWidgets);
      expect(banner, findsOneWidget);

      router.go(AppRoutes.photos);
      await settle(tester);
      expect(find.byType(PhotosPage), findsOneWidget);
      expect(find.byType(Image), findsWidgets);
      expect(banner, findsOneWidget);

      router.go(AppRoutes.calendar);
      await settle(tester);
      expect(find.byType(CalendarPage), findsOneWidget);
      expect(find.textContaining('Pottery class'), findsWidgets);

      router.go(AppRoutes.music);
      await settle(tester);
      expect(find.byType(MusicPage), findsOneWidget);
      expect(find.text('First Light'), findsWidgets);

      router.go(AppRoutes.settingsTab(SettingsTab.device));
      await settle(tester);
      expect(find.byType(SettingsPage), findsOneWidget);
      expect(find.text('Backend hosts'), findsNothing);
      expect(network.clients, clientsBefore);

      await tester.tap(find.byKey(const ValueKey('demo_mode_exit')));
      await settle(tester);

      expect(settings.demoMode.value, isFalse);
      expect(settings.activeHost, 'https://quark.local');
      expect(settings.sessionToken, isNull);
      expect(find.byType(LoginPage), findsOneWidget);
      expect(banner, findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 1));
    });
  }
}
