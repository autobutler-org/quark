import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/services/vault_autofill_settings.dart';
import 'package:quark/widgets/settings/settings_apps_tab.dart';
import 'package:quark/widgets/settings/vault_autofill_setting.dart';

class _FakeVaultAutofillSettings implements VaultAutofillSettings {
  _FakeVaultAutofillSettings({
    this.supported = true,
    this.enabled = false,
    this.openSucceeds = true,
    this.enableOnOpen = false,
  });

  bool supported;
  bool enabled;
  bool openSucceeds;
  bool enableOnOpen;
  int openCalls = 0;

  @override
  Future<bool> isSupported() async => supported;

  @override
  Future<bool> isEnabled() async => enabled;

  @override
  Future<bool> openSettings() async {
    openCalls++;
    if (enableOnOpen) {
      enabled = true;
    }
    return openSucceeds;
  }
}

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('hides itself when Android autofill is not supported', (
    tester,
  ) async {
    final fake = _FakeVaultAutofillSettings(supported: false);

    await tester.pumpWidget(wrap(VaultAutofillSetting(settings: fake)));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('settings_vault_autofill_toggle')),
      findsNothing,
    );
    expect(find.text('Password autofill'), findsNothing);
  });

  testWidgets(
    'shows current status and opens Android autofill chooser on tap',
    (tester) async {
      final fake = _FakeVaultAutofillSettings(
        supported: true,
        enabled: false,
        enableOnOpen: true,
      );

      await tester.pumpWidget(wrap(VaultAutofillSetting(settings: fake)));
      await tester.pumpAndSettle();

      final toggleFinder = find.byKey(
        const ValueKey('settings_vault_autofill_toggle'),
      );
      expect(toggleFinder, findsOneWidget);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      expect(
        find.text(
          'Fill saved logins in other apps and browsers (turn on face or '
          'fingerprint unlock in Vault first).',
        ),
        findsOneWidget,
      );

      await tester.tap(toggleFinder);
      await tester.pumpAndSettle();

      expect(fake.openCalls, 1);
      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
      expect(
        find.text('Quark is your autofill service on this device.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'refreshes status when returning to the app from system Settings',
    (tester) async {
      final fake = _FakeVaultAutofillSettings(supported: true, enabled: false);

      await tester.pumpWidget(wrap(VaultAutofillSetting(settings: fake)));
      await tester.pumpAndSettle();

      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isFalse,
      );
      expect(
        find.text(
          'Fill saved logins in other apps and browsers (turn on face or '
          'fingerprint unlock in Vault first).',
        ),
        findsOneWidget,
      );

      // Simulate user choosing Quark in Android Settings and returning.
      fake.enabled = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(
        tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
        isTrue,
      );
    },
  );

  testWidgets('shows plain-language fallback guidance if chooser cannot open', (
    tester,
  ) async {
    final fake = _FakeVaultAutofillSettings(
      supported: true,
      enabled: false,
      openSucceeds: false,
    );

    await tester.pumpWidget(wrap(VaultAutofillSetting(settings: fake)));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('settings_vault_autofill_toggle')),
    );
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Open your device Settings and choose Quark as your autofill service.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('renders inside SettingsAppsTab when provided', (tester) async {
    final fake = _FakeVaultAutofillSettings(supported: true, enabled: true);

    await tester.pumpWidget(
      wrap(
        SettingsAppsTab(vaultAutofill: VaultAutofillSetting(settings: fake)),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Password autofill'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('settings_vault_autofill_toggle')),
      findsOneWidget,
    );
  });
}
