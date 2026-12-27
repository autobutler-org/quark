import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/settings/settings_appearance_tab.dart';
import 'package:quark/widgets/settings/settings_apps_tab.dart';
import 'package:quark/widgets/settings/settings_device_tab.dart';
import 'package:quark/widgets/settings/settings_notifications_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart'
    show expectTapTargetGuidelines, narrowViewport, setViewport, wideViewport;

/// #2740, #5170: the Appearance section offers every signed-in user a theme
/// color of their own and an admin the Quark's default, and the split sections
/// render flat with hairlines and 48dp touch targets.
void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    mockSecureStorage();
    // The device section's host manager reads the saved hosts.
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
    });
    await AppSettings.instance.load();
  });

  const userPicker = ValueKey('settings_theme_color');
  const quarkPicker = ValueKey('settings_quark_theme_color');

  Future<void> pumpAppearance(
    WidgetTester tester, {
    QuarkThemeColor themeColor = QuarkThemeColor.blue,
    bool followsQuarkThemeColor = true,
    QuarkThemeColor quarkThemeColor = QuarkThemeColor.blue,
    ValueChanged<String>? onThemeColorChanged,
    ValueChanged<String>? onQuarkThemeColorChanged,
  }) async {
    setViewport(tester, const Size(800, 2400));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: SettingsAppearanceTab(
            theme: ThemeMode.system,
            onThemeChanged: (_) {},
            themeColor: themeColor,
            followsQuarkThemeColor: followsQuarkThemeColor,
            quarkThemeColor: quarkThemeColor,
            onThemeColorChanged: onThemeColorChanged,
            onQuarkThemeColorChanged: onQuarkThemeColorChanged,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Finder within(ValueKey<String> picker, String key) =>
      find.descendant(of: find.byKey(picker), matching: find.byKey(Key(key)));

  testWidgets('signed out, there is no theme color to pick', (tester) async {
    await pumpAppearance(tester);

    expect(find.byType(QuarkThemeColorPicker), findsNothing);
    expect(find.text('Theme color'), findsNothing);
  });

  testWidgets('a member gets their own picker and no Quark default', (
    tester,
  ) async {
    await pumpAppearance(tester, onThemeColorChanged: (_) {});

    expect(find.text('Theme color'), findsOneWidget);
    expect(find.byKey(userPicker), findsOneWidget);
    expect(find.text("This Quark's default"), findsNothing);
    expect(find.byKey(quarkPicker), findsNothing);
  });

  testWidgets('an admin gets both pickers', (tester) async {
    await pumpAppearance(
      tester,
      themeColor: QuarkThemeColor.violet,
      followsQuarkThemeColor: false,
      quarkThemeColor: QuarkThemeColor.lime,
      onThemeColorChanged: (_) {},
      onQuarkThemeColorChanged: (_) {},
    );

    expect(find.text("This Quark's default"), findsOneWidget);
    final user = tester.widget<QuarkThemeColorPicker>(find.byKey(userPicker));
    expect(user.value, QuarkThemeColor.violet);
    expect(user.usingDefault, isFalse);
    expect(user.onUseDefault, isNotNull);
    final quark = tester.widget<QuarkThemeColorPicker>(find.byKey(quarkPicker));
    expect(quark.value, QuarkThemeColor.lime);
    // The Quark's default has no default of its own to fall back to.
    expect(quark.onUseDefault, isNull);
    expect(within(quarkPicker, 'theme_color_use_default'), findsNothing);
  });

  testWidgets('each picker reports storage strings to its own callback', (
    tester,
  ) async {
    final mine = <String>[];
    final quarks = <String>[];
    await pumpAppearance(
      tester,
      onThemeColorChanged: mine.add,
      onQuarkThemeColorChanged: quarks.add,
    );

    await tester.tap(within(userPicker, 'theme_color_swatch_violet'));
    await tester.tap(within(userPicker, 'theme_color_use_default'));
    await tester.tap(within(quarkPicker, 'theme_color_swatch_lime'));
    await tester.tap(within(quarkPicker, 'theme_color_custom'));

    // Empty is "follow this Quark".
    expect(mine, ['violet', '']);
    expect(quarks.first, 'lime');
    expect(quarks.last, matches(RegExp(r'^#[0-9a-f]{6}$')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('following the Quark marks the default choice', (tester) async {
    await pumpAppearance(
      tester,
      themeColor: QuarkThemeColor.lime,
      quarkThemeColor: QuarkThemeColor.lime,
      onThemeColorChanged: (_) {},
    );

    final picker = tester.widget<QuarkThemeColorPicker>(find.byKey(userPicker));
    expect(picker.usingDefault, isTrue);
    expect(picker.value, QuarkThemeColor.lime);
  });

  // #2493, #5470: Notifications lives on its own tab.
  testWidgets(
    'Notifications tab shows the controls it is given, or a signed-out note',
    (tester) async {
      const slot = ValueKey('notifications_slot');
      setViewport(tester, const Size(800, 1200));
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          home: const Scaffold(body: SettingsNotificationsTab()),
        ),
      );
      expect(find.byKey(slot), findsNothing);
      expect(find.text('Sign in to manage notifications.'), findsOneWidget);

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          home: const Scaffold(
            body: SettingsNotificationsTab(
              backupReminder: Text('Reminder'),
              notifications: Text('Switches', key: slot),
            ),
          ),
        ),
      );
      expect(find.byKey(slot), findsOneWidget);
      expect(find.text('This phone'), findsOneWidget);
      expect(find.text('Reminder'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets(
      'Appearance, Device and Apps rows render flat with hairlines and 48dp touch targets at $size',
      (tester) async {
        setViewport(tester, size);
        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            home: Scaffold(
              body: SettingsAppearanceTab(
                theme: ThemeMode.system,
                onThemeChanged: (_) {},
                highContrast: false,
                onHighContrastChanged: (_) {},
                leftHanded: false,
                onLeftHandedChanged: (_) {},
                themeColor: QuarkThemeColor.classic,
                followsQuarkThemeColor: true,
                quarkThemeColor: QuarkThemeColor.classic,
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        for (final target in [
          find.byKey(const ValueKey('settings_high_contrast')),
          find.byKey(const ValueKey('settings_left_handed')),
        ]) {
          expect(
            find.ancestor(of: target, matching: find.byType(Card)),
            findsNothing,
          );
        }
        expect(find.byType(Divider), findsWidgets);
        await expectTapTargetGuidelines(tester);

        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            home: Scaffold(
              body: SettingsDeviceTab(
                refreshIntervalSeconds: 15,
                onRefreshIntervalChanged: (_) {},
                demoMode: false,
                onDemoModeChanged: (_) {},
                onHostsChanged: () {},
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        for (final target in [
          find.byKey(const ValueKey('host_row_0')),
          find.text('Demo mode'),
        ]) {
          expect(
            find.ancestor(of: target, matching: find.byType(Card)),
            findsNothing,
          );
        }
        await expectTapTargetGuidelines(tester);

        await tester.pumpWidget(
          MaterialApp(
            theme: QuarkTheme.dark(themeColor: QuarkThemeColor.classic),
            home: Scaffold(body: SettingsAppsTab(onImportCloud: () {})),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.ancestor(
            of: find.byKey(const ValueKey('settings_import_cloud')),
            matching: find.byType(Card),
          ),
          findsNothing,
        );
        await expectTapTargetGuidelines(tester);
      },
    );
  }

  testWidgets('has a group for folder backup only with a section (#5574)', (
    tester,
  ) async {
    final group = find.byKey(const ValueKey('settings_device_group_files'));
    for (final section in [null, const Text('Folder backup')]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsDeviceTab(
              refreshIntervalSeconds: 15,
              onRefreshIntervalChanged: (_) {},
              demoMode: false,
              onDemoModeChanged: (_) {},
              onHostsChanged: () {},
              computerBackup: section,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(group, section == null ? findsNothing : findsOneWidget);
    }
  });

  testWidgets('names the group for where the computers are (#5579)', (
    tester,
  ) async {
    for (final section in [null, const Text('Folder backup')]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SettingsDeviceTab(
              refreshIntervalSeconds: 15,
              onRefreshIntervalChanged: (_) {},
              demoMode: false,
              onDemoModeChanged: (_) {},
              onHostsChanged: () {},
              computerBackup: section,
              computerStatus: const Text('Other computers'),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('Other computers'), findsOneWidget);
      expect(
        find.text(
          section == null
              ? 'Files on your computers'
              : 'Files on this computer',
        ),
        findsOneWidget,
      );
    }
  });
}
