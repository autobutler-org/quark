import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/settings/settings_about_tab.dart';

/// #4510: the About tab credits the external lensfun lens database (CC-BY-SA 3.0).
void main() {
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
