import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/settings/settings_general_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

typedef _GeneralToggleSpec = ({
  String name,
  ValueKey<String> key,
  String label,
  SettingsGeneralTab Function({bool value, ValueChanged<bool>? onChanged})
  buildTab,
  ValueNotifier<bool> Function() notifier,
  Future<void> Function(bool) save,
});

/// #1812, #2601: the General tab's boolean toggles and the settings they save.
void main() {
  final specs = <_GeneralToggleSpec>[
    (
      name: 'left-handed mode',
      key: const ValueKey('settings_left_handed'),
      label: 'Left-handed mode',
      buildTab: ({bool value = false, ValueChanged<bool>? onChanged}) =>
          _baseTab(leftHanded: value, onLeftHandedChanged: onChanged),
      notifier: () => AppSettings.instance.leftHanded,
      save: AppSettings.instance.setLeftHanded,
    ),
    (
      name: 'high contrast',
      key: const ValueKey('settings_high_contrast'),
      label: 'High contrast',
      buildTab: ({bool value = false, ValueChanged<bool>? onChanged}) =>
          _baseTab(highContrast: value, onHighContrastChanged: onChanged),
      notifier: () => AppSettings.instance.highContrast,
      save: AppSettings.instance.setHighContrast,
    ),
  ];

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    mockSecureStorage();
    // The tab's host manager reads the saved hosts.
    SharedPreferences.setMockInitialValues({
      'hosts': jsonEncode([
        {'name': 'One', 'hostAddress': 'http://one.local'},
      ]),
    });
    await AppSettings.instance.load();
  });

  Future<void> pumpTab(
    WidgetTester tester,
    SettingsGeneralTab tab, {
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(body: tab),
      ),
    );
    await tester.pump();
  }

  for (final (label, size) in [
    ('narrow', narrowViewport),
    ('wide', wideViewport),
  ]) {
    testWidgets('toggles lay out without overflow ($label)', (tester) async {
      await pumpTab(
        tester,
        _baseTab(onLeftHandedChanged: (_) {}, onHighContrastChanged: (_) {}),
        size: size,
      );
      for (final spec in specs) {
        expect(find.byKey(spec.key), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  for (final spec in specs) {
    group(spec.name, () {
      testWidgets('flipping the switch reports the new value', (tester) async {
        bool? reported;
        await pumpTab(tester, spec.buildTab(onChanged: (v) => reported = v));

        expect(find.text(spec.label), findsOneWidget);
        await tester.ensureVisible(find.byKey(spec.key));
        await tester.tap(find.byKey(spec.key));
        expect(reported, isTrue);
        expect(tester.takeException(), isNull);
      });

      testWidgets('the switch shows the saved value', (tester) async {
        await pumpTab(tester, spec.buildTab(value: true, onChanged: (_) {}));

        final tile = tester.widget<SettingsRow>(find.byKey(spec.key));
        expect(tile.value, isTrue);
      });

      testWidgets('without a handler there is no switch', (tester) async {
        await pumpTab(tester, spec.buildTab());

        expect(find.byKey(spec.key), findsNothing);
      });

      test('is off by default and survives a reload', () async {
        expect(spec.notifier().value, isFalse);

        await spec.save(true);
        spec.notifier().value = false;
        await AppSettings.instance.load();

        expect(spec.notifier().value, isTrue);
      });
    });
  }
}

SettingsGeneralTab _baseTab({
  bool leftHanded = false,
  ValueChanged<bool>? onLeftHandedChanged,
  bool highContrast = false,
  ValueChanged<bool>? onHighContrastChanged,
}) => SettingsGeneralTab(
  theme: ThemeMode.system,
  onThemeChanged: (_) {},
  leftHanded: leftHanded,
  onLeftHandedChanged: onLeftHandedChanged,
  highContrast: highContrast,
  onHighContrastChanged: onHighContrastChanged,
  themeColor: QuarkThemeColor.classic,
  followsQuarkThemeColor: true,
  quarkThemeColor: QuarkThemeColor.classic,
  refreshIntervalSeconds: 15,
  onRefreshIntervalChanged: (_) {},
  demoMode: false,
  onDemoModeChanged: (_) {},
  onHostsChanged: () {},
);
