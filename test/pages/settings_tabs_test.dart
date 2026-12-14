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

/// #2350: Settings is tabs, each with its own URL; since #4152 three of them,
/// this device and this account. Every tab lays out on a phone and on a
/// desktop, shows what it is meant to hold, and reports a tab the user picks
/// so the router can move the address bar.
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
  Future<List<SettingsTab>> pumpAt(
    WidgetTester tester,
    SettingsTab tab,
    Size size,
  ) async {
    setViewport(tester, size);

    final selected = <SettingsTab>[];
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

  /// The open tab's list. Found by type, since the tab bar and the pages
  /// under it scroll too.
  Finder tabList() => find
      .descendant(of: find.byType(ListView), matching: find.byType(Scrollable))
      .first;

  /// A line only that tab shows.
  const marker = {
    SettingsTab.general: 'Backend hosts',
    SettingsTab.account: 'Sign out',
    SettingsTab.about: 'Software Bill of Materials',
  };

  const viewports = {'narrow': Size(360, 640), 'wide': Size(1280, 800)};

  for (final tab in SettingsTab.values) {
    for (final MapEntry(key: name, value: size) in viewports.entries) {
      testWidgets('the ${tab.slug} tab lays out, $name', (tester) async {
        await pumpAt(tester, tab, size);

        expect(tester.takeException(), isNull);
        // The disconnected banner heads the tab and fills a phone's screen,
        // so the tab's own content is further down.
        await tester.scrollUntilVisible(
          find.text(marker[tab]!),
          200,
          scrollable: tabList(),
        );
        expect(tester.takeException(), isNull);
        expect(find.text(marker[tab]!), findsOneWidget);
        for (final other in SettingsTab.values.where((t) => t != tab)) {
          expect(find.text(marker[other]!), findsNothing);
        }
      });
    }
  }

  testWidgets('keeps the destructive entries off the first tab', (
    tester,
  ) async {
    await pumpAt(tester, SettingsTab.general, const Size(1280, 800));

    expect(find.byKey(const ValueKey('settings_delete_account')), findsNothing);
    expect(find.byKey(const ValueKey('settings_reset_quark')), findsNothing);
  });

  // #4152: the Quark-wide tabs moved to System, even for an admin.
  testWidgets('shows an admin only General, Account and About', (tester) async {
    await pumpAt(tester, SettingsTab.general, const Size(1280, 800));

    for (final gone in ['network', 'updates', 'features']) {
      expect(find.byKey(ValueKey('tab_$gone')), findsNothing);
    }
    for (final kept in ['general', 'account', 'about']) {
      expect(find.byKey(ValueKey('tab_$kept')), findsOneWidget);
    }
  });

  // #4152: a 390 dp phone shows all three without scrolling the row.
  testWidgets('the three tabs fit a phone side by side', (tester) async {
    await pumpAt(tester, SettingsTab.general, const Size(390, 844));

    expect(tester.takeException(), isNull);
    expect(tester.widget<TabBar>(find.byType(TabBar)).isScrollable, isFalse);
    final bar = tester.getRect(find.byType(TabBar));
    for (final kept in ['general', 'account', 'about']) {
      final tab = tester.getRect(find.byKey(ValueKey('tab_$kept')));
      expect(tab.left, greaterThanOrEqualTo(bar.left));
      expect(tab.right, lessThanOrEqualTo(bar.right));
    }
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
    expect(find.text('Mount'), findsNothing);
  });

  testWidgets('reports the tab the user picks', (tester) async {
    final selected = await pumpAt(
      tester,
      SettingsTab.general,
      const Size(1280, 800),
    );

    await tester.tap(find.byKey(const ValueKey('tab_about')));
    await tester.pump();

    expect(selected, [SettingsTab.about]);
  });
}
