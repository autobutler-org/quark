import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/settings/landing_app_setting.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Settings › Account card picking which app Quark opens on (#4120).
void main() {
  Future<void> pumpSetting(
    WidgetTester tester, {
    required Set<GrantableApp> availableApps,
    required GrantableApp? selected,
    required ValueChanged<GrantableApp?> onChanged,
    bool isBusy = false,
    String? error,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: LandingAppSetting(
            availableApps: availableApps,
            selected: selected,
            isBusy: isBusy,
            error: error,
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }

  testWidgets('lists Automatic and only granted apps, picks app and Automatic', (
    tester,
  ) async {
    final picks = <GrantableApp?>[];
    GrantableApp? current;

    await pumpSetting(
      tester,
      availableApps: const {GrantableApp.photos, GrantableApp.chat},
      selected: current,
      onChanged: picks.add,
    );

    expect(find.text('Quark opens on'), findsOneWidget);
    expect(find.text('Automatic'), findsOneWidget);
    expect(
      find.text('Automatic opens Photos when you sign in.'),
      findsOneWidget,
    );

    final dropdown = find.byKey(const ValueKey('settings_landing_app'));
    await tester.tap(dropdown);
    await tester.pumpAndSettle();

    expect(find.text('Files'), findsNothing);
    expect(find.text('Photos'), findsOneWidget);
    expect(find.text('Chat'), findsOneWidget);

    await tester.tap(find.text('Chat').last);
    await tester.pumpAndSettle();
    expect(picks, [GrantableApp.chat]);

    await pumpSetting(
      tester,
      availableApps: const {GrantableApp.photos, GrantableApp.chat},
      selected: GrantableApp.chat,
      onChanged: picks.add,
    );
    expect(
      find.text(
        'Opens Chat when you sign in. Direct links still open where they point.',
      ),
      findsOneWidget,
    );

    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Automatic').last);
    await tester.pumpAndSettle();
    expect(picks, [GrantableApp.chat, null]);
  });

  testWidgets(
    'shows revoked choice cleanly with automatic fallback explanation and lets user clear it',
    (tester) async {
      final picks = <GrantableApp?>[];
      await pumpSetting(
        tester,
        availableApps: const {GrantableApp.photos},
        selected: GrantableApp.chat,
        onChanged: picks.add,
      );

      expect(find.text('Chat (not available)'), findsOneWidget);
      expect(
        find.text(
          "Chat isn't available on your account right now, so Quark opens on Photos.",
        ),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('settings_landing_app')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Automatic').last);
      await tester.pumpAndSettle();
      expect(picks, [null]);
    },
  );

  testWidgets('shows busy loader and error copy', (tester) async {
    await pumpSetting(
      tester,
      availableApps: const {GrantableApp.files},
      selected: GrantableApp.files,
      isBusy: true,
      error: "Couldn't save the app Quark opens on.",
      onChanged: (_) => fail('should be disabled while busy'),
    );

    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.text("Couldn't save the app Quark opens on."), findsOneWidget);
    expect(
      tester
          .widget<QuarkDropdownField<String>>(
            find.byKey(const ValueKey('settings_landing_app')),
          )
          .onChanged,
      isNull,
    );
  });
}
