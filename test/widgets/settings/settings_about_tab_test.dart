import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/settings/settings_about_tab.dart';

/// #4510, #3988: the About tab exposes Privacy Policy right below Terms of
/// Service and credits the external lensfun lens database (CC-BY-SA 3.0).
void main() {
  testWidgets(
    'shows Privacy Policy row below Terms of Service and opens on tap',
    (tester) async {
      var openedPrivacy = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsAboutTab(
              appVersion: 'v1.0.0',
              appReleaseUrl: null,
              onOpenReleaseNotes: (_) {},
              onOpenTerms: () {},
              onOpenPrivacy: () => openedPrivacy++,
              onOpenApiExplorer: () {},
              isLoadingSbom: false,
              sbomError: null,
              flutterSbom: const [],
              goSbom: null,
            ),
          ),
        ),
      );

      final termsRow = find.text('Terms of Service');
      final privacyRow = find.byKey(const ValueKey('settings_privacy_policy'));
      final apiRow = find.byKey(const ValueKey('settings_api_explorer'));

      expect(termsRow, findsOneWidget);
      expect(privacyRow, findsOneWidget);
      expect(
        tester.getTopLeft(privacyRow).dy,
        greaterThan(tester.getTopLeft(termsRow).dy),
      );
      expect(
        tester.getTopLeft(privacyRow).dy,
        lessThan(tester.getTopLeft(apiRow).dy),
      );

      await tester.tap(privacyRow);
      expect(openedPrivacy, 1);
    },
  );

  testWidgets('credits lensfun lens database and opens its URL on tap', (
    tester,
  ) async {
    final openedUrls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsAboutTab(
            appVersion: 'v1.0.0',
            appReleaseUrl: null,
            onOpenReleaseNotes: openedUrls.add,
            onOpenTerms: () {},
            onOpenPrivacy: () {},
            onOpenApiExplorer: () {},
            isLoadingSbom: false,
            sbomError: null,
            flutterSbom: const [],
            goSbom: null,
          ),
        ),
      ),
    );

    final row = find.byKey(const ValueKey('settings_lensfun_attribution'));
    await tester.scrollUntilVisible(row, 200);
    expect(row, findsOneWidget);
    expect(find.text('lensfun lens database'), findsOneWidget);
    expect(find.textContaining('CC-BY-SA 3.0'), findsOneWidget);

    await tester.tap(row);
    expect(openedUrls, [SettingsAboutTab.lensfunUrl]);
  });
}
