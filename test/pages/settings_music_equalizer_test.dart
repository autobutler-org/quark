import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/pages/settings_page.dart';
import 'package:quark/router.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/settings/settings_general_tab.dart';
import 'package:quark_widgets/quark_widgets.dart'
    show EqualizerPreset, EqualizerSettings;

import '../support/secure_storage.dart';
import '../support/tap_target_guidelines.dart' show setViewport;
import '../support/unreachable_quark.dart';

/// #4766: Settings shows the music equalizer to a signed-in account and
/// saves what it changes into [AppSettings].
void main() {
  final settings = AppSettings.instance;
  const toggle = ValueKey('settings_music_eq');

  setUpAll(mockSecureStorage);

  late HttpOverrides? priorOverrides;

  Future<void> reset() async {
    while (settings.hosts.isNotEmpty) {
      await settings.removeHost(settings.hosts.length - 1);
    }
    await settings.setSessionToken(null);
    settings.musicEqualizer.value = EqualizerSettings.off;
  }

  setUp(() async {
    priorOverrides = HttpOverrides.current;
    HttpOverrides.global = UnreachableQuarkHttpOverrides();
    await reset();
  });

  tearDown(() async {
    HttpOverrides.global = priorOverrides;
    await reset();
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    setViewport(tester, const Size(1200, 2400));
    final priorOnError = FlutterError.onError;
    addTearDown(() => FlutterError.onError = priorOnError);
    FlutterError.onError = (details) {
      if (details.exceptionAsString().contains('overflowed')) return;
      priorOnError?.call(details);
    };
    await tester.pumpWidget(
      MaterialApp(
        home: SettingsPage(tab: SettingsTab.general, onTabSelected: (_) {}),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  /// The General tab's own list, not the scroll views inside it.
  final list = find
      .descendant(
        of: find.byType(SettingsGeneralTab),
        matching: find.byType(Scrollable),
      )
      .first;

  testWidgets('is not offered signed out', (tester) async {
    await pumpSettings(tester);
    expect(find.byKey(toggle), findsNothing);
  });

  testWidgets('saves a change for the signed-in account', (tester) async {
    await settings.addHost(
      HostEntry(name: 'Quark', hostAddress: 'https://quark.local'),
    );
    await settings.setSessionToken('a-session');
    await settings.setUsername('ada');
    await pumpSettings(tester);

    await tester.scrollUntilVisible(find.byKey(toggle), 300, scrollable: list);
    await tester.ensureVisible(find.byKey(toggle));
    await tester.pump();
    await tester.tap(find.byKey(toggle));
    await tester.pump();
    expect(settings.musicEqualizer.value.enabled, isTrue);

    const preset = ValueKey('settings_music_eq_preset_moreBass');
    await tester.scrollUntilVisible(find.byKey(preset), 300, scrollable: list);
    await tester.ensureVisible(find.byKey(preset));
    await tester.pump();
    await tester.tap(find.byKey(preset));
    await tester.pump();
    expect(
      settings.musicEqualizer.value.gainsDb,
      EqualizerPreset.moreBass.gainsDb,
    );
    // Not the web, so the help says there is no limiter yet.
    expect(find.textContaining('no limiter yet'), findsOneWidget);
  });
}
