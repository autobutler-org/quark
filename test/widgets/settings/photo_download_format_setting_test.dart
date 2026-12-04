import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_download_format.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/widgets/settings/settings_general_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/secure_storage.dart';
import '../../support/tap_target_guidelines.dart' show setViewport;

/// #4188: the General tab's "Photo downloads" choice, Original or Most
/// compatible (JPEG), and the setting it saves.
void main() {
  const original = ValueKey('settings_photo_download_original');
  const compatible = ValueKey('settings_photo_download_compatible');
  final hosts = jsonEncode([
    {'name': 'One', 'hostAddress': 'http://one.local'},
  ]);

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    mockSecureStorage();
    // The tab's host manager reads the saved hosts.
    SharedPreferences.setMockInitialValues({'hosts': hosts});
    await AppSettings.instance.load();
  });

  Future<void> pumpTab(
    WidgetTester tester, {
    required Size size,
    PhotoDownloadFormat format = PhotoDownloadFormat.original,
    ValueChanged<PhotoDownloadFormat>? onChanged,
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: SettingsGeneralTab(
            theme: ThemeMode.system,
            onThemeChanged: (_) {},
            themeColor: QuarkThemeColor.classic,
            followsQuarkThemeColor: true,
            quarkThemeColor: QuarkThemeColor.classic,
            photoDownloadFormat: format,
            onPhotoDownloadFormatChanged: onChanged,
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
  }

  bool checked(WidgetTester tester, ValueKey<String> key) =>
      tester
          .widget<RadioListTile<PhotoDownloadFormat>>(find.byKey(key))
          .value ==
      tester
          .widget<RadioGroup<PhotoDownloadFormat>>(
            find.ancestor(
              of: find.byKey(key),
              matching: find.byType(RadioGroup<PhotoDownloadFormat>),
            ),
          )
          .groupValue;

  for (final (name, size) in [
    ('narrow', const Size(360, 640)),
    ('wide', const Size(1280, 800)),
  ]) {
    testWidgets('$name: shows the saved choice with a note on each', (
      tester,
    ) async {
      await pumpTab(
        tester,
        size: size,
        format: PhotoDownloadFormat.compatible,
        onChanged: (_) {},
      );
      await tester.ensureVisible(find.byKey(compatible));

      expect(find.text('Photo downloads'), findsOneWidget);
      expect(find.text('Most compatible (JPEG)'), findsOneWidget);
      expect(find.textContaining('open anywhere'), findsOneWidget);
      expect(find.textContaining('exactly as it was taken'), findsOneWidget);
      expect(checked(tester, compatible), isTrue);
      expect(checked(tester, original), isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$name: picking a format reports it', (tester) async {
      PhotoDownloadFormat? reported;
      await pumpTab(tester, size: size, onChanged: (f) => reported = f);

      await tester.scrollUntilVisible(find.byKey(compatible), 200);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(compatible));
      await tester.pump();

      expect(reported, PhotoDownloadFormat.compatible);
    });
  }

  testWidgets('without a handler there is no choice', (tester) async {
    await pumpTab(tester, size: const Size(1280, 800));

    expect(find.text('Photo downloads'), findsNothing);
  });

  test('the setting is Original by default and survives a reload', () async {
    final settings = AppSettings.instance;
    expect(settings.photoDownloadFormat.value, PhotoDownloadFormat.original);

    await settings.setPhotoDownloadFormat(PhotoDownloadFormat.compatible);
    settings.photoDownloadFormat.value = PhotoDownloadFormat.original;
    await settings.load();

    expect(settings.photoDownloadFormat.value, PhotoDownloadFormat.compatible);
  });

  test(
    'a stored format the app does not know falls back to Original',
    () async {
      SharedPreferences.setMockInitialValues({
        'hosts': hosts,
        'photoDownloadFormat': 'png',
      });
      AppSettings.instance.photoDownloadFormat.value =
          PhotoDownloadFormat.compatible;
      await AppSettings.instance.load();

      expect(
        AppSettings.instance.photoDownloadFormat.value,
        PhotoDownloadFormat.original,
      );
    },
  );
}
