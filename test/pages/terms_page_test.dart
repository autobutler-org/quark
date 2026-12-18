import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:quark/pages/privacy_page.dart';
import 'package:quark/pages/terms_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/terms/agree_button.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;

/// #2064: saving a new Quark replaced the flow with the full terms and an
/// I Agree button, with nothing on the page tying them to the Quark that had
/// just been added. It read as a hijack rather than a step of adding a host.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // The session token lives in secure storage on native platforms, and
    // there's no plugin behind it in a unit test.
    mockSecureStorage();
  });

  final settings = AppSettings.instance;
  final intro = find.byKey(const ValueKey('terms_host_intro'));

  Future<void> clearHosts() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
  }

  setUp(clearHosts);
  tearDown(clearHosts);

  Future<void> pumpTerms(WidgetTester tester, Size size) async {
    setViewport(tester, size);

    await tester.pumpWidget(const MaterialApp(home: TermsPage()));
    await tester.pumpAndSettle();
  }

  for (final (label, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('$label: says which Quark the terms are for and why', (
      tester,
    ) async {
      await settings.addHost(
        HostEntry(name: 'Attic', hostAddress: 'https://quark-2064.local'),
      );
      await pumpTerms(tester, size);

      expect(intro, findsOneWidget);
      expect(
        find.descendant(of: intro, matching: find.textContaining('Attic')),
        findsOneWidget,
      );
      // Above the terms, so it is read before the wall of text it explains.
      expect(
        tester.getTopLeft(intro).dy,
        lessThan(tester.getTopLeft(find.text('Terms and Conditions')).dy),
      );
      expect(find.byType(AgreeButton), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a Quark saved without a name is still explained', (
    tester,
  ) async {
    await settings.addHost(
      HostEntry(name: '', hostAddress: 'https://quark-2064.local'),
    );
    await pumpTerms(tester, const Size(360, 640));

    expect(
      find.descendant(of: intro, matching: find.textContaining('this Quark')),
      findsOneWidget,
    );
  });

  testWidgets('rereading accepted terms carries no intro', (tester) async {
    await settings.addHost(
      HostEntry(name: 'Attic', hostAddress: 'https://quark-2064.local'),
    );
    await settings.acceptTerms();
    await pumpTerms(tester, const Size(360, 640));

    expect(intro, findsNothing);
  });

  testWidgets('no Quark configured carries no intro', (tester) async {
    await pumpTerms(tester, const Size(360, 640));

    expect(intro, findsNothing);
  });

  testWidgets('Privacy Policy link opens /privacy from Terms', (tester) async {
    setViewport(tester, const Size(390, 844));
    String? landed;
    final testRouter = GoRouter(
      initialLocation: AppRoutes.terms,
      routes: [
        GoRoute(path: AppRoutes.terms, builder: (_, _) => const TermsPage()),
        GoRoute(
          path: AppRoutes.privacy,
          builder: (_, state) {
            landed = state.uri.toString();
            return PrivacyPage(
              initialSection:
                  state.uri.queryParameters[AppRoutes.privacySectionParam],
            );
          },
        ),
      ],
    );
    addTearDown(testRouter.dispose);

    await tester.pumpWidget(
      MaterialApp.router(
        theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
        routerConfig: testRouter,
      ),
    );
    await tester.pumpAndSettle();

    final link = find.byKey(const ValueKey('terms_privacy_policy_link'));
    expect(link, findsOneWidget);
    await tester.ensureVisible(link);
    await tester.tap(link);
    await tester.pumpAndSettle();

    expect(find.byType(PrivacyPage), findsOneWidget);
    expect(landed, AppRoutes.privacy);
  });
}
