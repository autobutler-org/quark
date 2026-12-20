import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/feature_flag.dart';
import 'package:quark/pages/settings_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';

import '../support/tap_target_guidelines.dart' show setViewport;
import '../support/unreachable_quark.dart';
import '../support/secure_storage.dart';

/// #2350, #5166: Settings is sections, each with its own URL. General,
/// Account and About are this device and this account (#4152); they show
/// what they are meant to hold, and the page reports a section the user
/// picks so the router can move the address bar. The sections for the whole
/// Quark are in `settings_quark_sections_test.dart`.
void main() {
  final settings = AppSettings.instance;

  setUpAll(mockSecureStorage);

  late HttpOverrides? priorOverrides;

  Future<void> reset() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    await settings.setSessionToken(null);
    settings.isAdmin.value = false;
    settings.featureFlags.value = const [];
  }

  const notes = FeatureFlag(
    key: 'notes',
    label: 'Notes',
    description: 'Hides Notes; stored notes are kept.',
    enabled: true,
  );

  setUp(() async {
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    await reset();
    // Signed in as an admin, so every admin-only row is on screen too.
    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-session');
    await settings.setUsername('ada');
    settings.isAdmin.value = true;
    settings.featureFlags.value = const [notes];
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    await reset();
  });

  /// Pumps Settings on [tab] at [size]. It never settles, since the SBOM
  /// spinner keeps turning, so it pumps far enough for every load to fail.
  Future<List<SettingsTab?>> pumpAt(
    WidgetTester tester,
    SettingsTab tab,
    Size size,
  ) async {
    setViewport(tester, size);

    final selected = <SettingsTab?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(tab: tab, onTabSelected: selected.add),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    return selected;
  }

  /// The open section's list. Found under the section, since the list of
  /// sections beside it scrolls too.
  Finder tabList() => find
      .descendant(
        of: find.byKey(const ValueKey('settings_hub_content_general')),
        matching: find.byType(Scrollable),
      )
      .first;

  testWidgets('keeps the destructive entries off General', (tester) async {
    await pumpAt(tester, SettingsTab.general, const Size(1280, 800));

    expect(find.byKey(const ValueKey('settings_delete_account')), findsNothing);
    expect(find.byKey(const ValueKey('settings_reset_quark')), findsNothing);
  });

  // #4152: remote access on this phone moved from Network to General, under
  // This device, and a member reaches it too.
  testWidgets('General ends with This device, for a member too', (
    tester,
  ) async {
    settings.isAdmin.value = false;
    await pumpAt(tester, SettingsTab.general, const Size(1280, 800));
    final section = find.byKey(const ValueKey('settings_this_device'));
    await tester.scrollUntilVisible(section, 200, scrollable: tabList());

    expect(section, findsOneWidget);
    expect(
      find.descendant(of: section, matching: find.text('This device')),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(section).dy,
      greaterThan(
        tester
            .getTopLeft(find.byKey(const ValueKey('settings_open_storage')))
            .dy,
      ),
    );
  });

  testWidgets('links to the drives instead of listing them', (tester) async {
    await pumpAt(tester, SettingsTab.general, const Size(1280, 800));
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('settings_open_storage')),
      200,
      scrollable: tabList(),
    );

    expect(find.byKey(const ValueKey('settings_open_storage')), findsOneWidget);
  });

  testWidgets('reports the section the user picks', (tester) async {
    final selected = await pumpAt(
      tester,
      SettingsTab.general,
      const Size(1280, 800),
    );

    await tester.tap(find.byKey(const ValueKey('settings_hub_row_about')));
    await tester.pump();

    expect(selected, [SettingsTab.about]);
  });
}
