import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/pages/settings_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/layout/theme_toggle_button.dart';
import 'package:quark/widgets/settings/settings_device_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;
import '../../support/unreachable_quark.dart';
import '../../support/secure_storage.dart';

/// #2053: the app bar's theme toggle and the Theme radios in Settings show one
/// setting, so changing it from either moves the other.
void main() {
  final settings = AppSettings.instance;

  const toggle = ValueKey('theme_toggle');

  late HttpOverrides? priorOverrides;

  setUp(() async {
    mockSecureStorage();
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    await settings.setThemeMode(ThemeMode.system);
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    await settings.setThemeMode(ThemeMode.system);
  });

  Future<void> pumpSettings(
    WidgetTester tester,
    Size size, {
    SettingsTab tab = SettingsTab.appearance,
  }) async {
    setViewport(tester, size);

    // Settings overflows its own app bar at any viewport; ignore only that.
    final priorOnError = FlutterError.onError;
    addTearDown(() => FlutterError.onError = priorOnError);
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) return;
      priorOnError?.call(details);
    };

    // The toggle is the app's, from the bar's trailing scope (#4150).
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => QuarkAppBarTrailing(
          actions: const [AppThemeToggle()],
          child: child!,
        ),
        home: SettingsPage(tab: tab),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  ThemeMode? selectedRadio(WidgetTester tester) => tester
      .widget<RadioGroup<ThemeMode>>(find.byType(RadioGroup<ThemeMode>))
      .groupValue;

  // A phone has the theme in its account sheet instead, covered by
  // app_bar_trailing_host_test.dart.
  for (final (name, size) in [
    ('tablet', const Size(700, 900)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('$name: the app bar toggle moves the Theme radios', (
      tester,
    ) async {
      await pumpSettings(tester, size);
      expect(selectedRadio(tester), ThemeMode.system);

      await tester.tap(find.byKey(toggle));
      await tester.pump();

      expect(settings.themeMode.value, ThemeMode.light);
      expect(selectedRadio(tester), ThemeMode.light);

      await tester.tap(find.byKey(toggle));
      await tester.pump();

      expect(selectedRadio(tester), ThemeMode.dark);
    });

    testWidgets('$name: a Theme radio moves the app bar toggle', (
      tester,
    ) async {
      await pumpSettings(tester, size);

      await tester.ensureVisible(find.text('Dark'));
      await tester.pump();
      await tester.tap(find.text('Dark'));
      await tester.pump();

      expect(settings.themeMode.value, ThemeMode.dark);
      expect(selectedRadio(tester), ThemeMode.dark);
      expect(find.byTooltip('Switch to light mode'), findsOneWidget);

      await tester.ensureVisible(find.text('System'));
      await tester.pump();
      await tester.tap(find.text('System'));
      await tester.pump();

      expect(settings.themeMode.value, ThemeMode.system);
      expect(selectedRadio(tester), ThemeMode.system);
    });
  }

  // #1914: signing in brings the account's interval, and the control shows it.
  testWidgets('the interval control follows the setting', (tester) async {
    addTearDown(() => settings.refreshInterval.value = 15);
    await pumpSettings(tester, const Size(1280, 800), tab: SettingsTab.device);
    // Not the only int dropdown on the tab, and lazily built below the fold.
    final section = find.byKey(
      ValueKey('section_${QuarkSection.slug('Auto-refresh interval')}'),
    );
    await tester.scrollUntilVisible(
      section,
      200,
      scrollable: find
          .descendant(
            of: find.byType(SettingsDeviceTab),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    int? shown() => tester
        .state<FormFieldState<int>>(
          find.descendant(
            of: section,
            matching: find.byType(DropdownButtonFormField<int>),
          ),
        )
        .value;
    expect(shown(), 15);

    settings.refreshInterval.value = 60;
    await tester.pump();

    expect(shown(), 60);
  });
}
