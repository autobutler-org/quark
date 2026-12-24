import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_lookup_setting_controller.dart';
import 'package:quark/models/lyrics_lookup.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/settings/lyrics_lookup_setting_section.dart';
import 'package:quark_widgets/quark_widgets.dart';

const _switch = ValueKey('settings_lyrics_lookup');

LyricsLookupSettings _settings(bool enabled) => LyricsLookupSettings(
  enabled: enabled,
  service: 'LRCLIB',
  host: 'lrclib.net',
);

/// The household's switch for looking up lyrics online, in Settings.
void main() {
  Future<void> pump(
    WidgetTester tester,
    LyricsLookupSettingController controller,
  ) async {
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: LyricsLookupSettingSection(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('starts off, names the service, and saves a flip', (
    tester,
  ) async {
    final saved = <bool>[];
    await pump(
      tester,
      LyricsLookupSettingController(
        getSettings: () async => _settings(false),
        saveEnabled: (on) async {
          saved.add(on);
          return _settings(on);
        },
      ),
    );

    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isFalse);
    expect(find.textContaining('LRCLIB (lrclib.net)'), findsOneWidget);
    expect(saved, isEmpty);

    await tester.tap(find.byKey(_switch));
    await tester.pumpAndSettle();

    expect(saved, [true]);
    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isTrue);
  });

  testWidgets('a failed save puts the switch back and says so', (tester) async {
    await pump(
      tester,
      LyricsLookupSettingController(
        getSettings: () async => _settings(false),
        saveEnabled: (_) async => throw const ApiException(500),
      ),
    );

    await tester.tap(find.byKey(_switch));
    await tester.pumpAndSettle();

    expect(tester.widget<SettingsRow>(find.byKey(_switch)).value, isFalse);
    expect(
      find.byKey(const ValueKey('settings_lyrics_lookup_error')),
      findsOneWidget,
    );
  });

  testWidgets('shows no switch until the Quark has answered', (tester) async {
    await pump(
      tester,
      LyricsLookupSettingController(
        getSettings: () async => throw const ApiException(500),
      ),
    );

    expect(find.byKey(_switch), findsNothing);
    expect(
      find.byKey(const ValueKey('settings_lyrics_lookup_error')),
      findsOneWidget,
    );
  });
}
