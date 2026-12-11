import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_map_settings_controller.dart';
import 'package:quark/models/photo_map.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/photo_locations/photo_map_settings.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMapTileSource;

import '../../support/tap_target_guidelines.dart'
    show narrowViewport, setViewport, wideViewport;

/// #4277: Settings › General › Photo map saves to the account, and an
/// admin also sets the Quark's defaults.
void main() {
  final settings = AppSettings.instance;
  late Map<String, dynamic> mine;
  late PhotoMapDefaults defaults;
  late List<PhotoMap> applied;
  Object? failLoad;

  setUp(() {
    mine = {};
    defaults = const PhotoMapDefaults();
    applied = [];
    failLoad = null;
  });
  tearDown(() => settings.isAdmin.value = false);

  PhotoMap resolve() => PhotoMap(
    enabled: (mine[PhotoMapChoice.enabledKey] as bool?) ?? defaults.enabled,
    tiles: PhotoMapTileSource.quark,
    defaults: defaults,
  );

  Future<void> pump(WidgetTester tester, Size size) async {
    setViewport(tester, size);
    final controller = PhotoMapSettingsController(
      fetchPhotoMap: () async {
        if (failLoad case final error?) throw error;
        return resolve();
      },
      fetchMySettings: () async => {...mine},
      saveChoice: ({enabled, tiles, customTileUrl}) async {
        mine = {...mine, PhotoMapChoice.enabledKey: ?enabled};
        return PhotoMapChoice.fromSettings(mine);
      },
      saveDefaults: (wanted) async => defaults = wanted,
      apply: (map) async => applied.add(map),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PhotoMapSettings(controller: controller),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  for (final size in [narrowViewport, wideViewport]) {
    final label = size == narrowViewport ? 'narrow' : 'wide';

    testWidgets('a member turns the map off for their account ($label)', (
      tester,
    ) async {
      await pump(tester, size);

      expect(find.text('For everyone on this Quark'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('settings_photo_map')));
      await tester.pumpAndSettle();

      expect(mine[PhotoMapChoice.enabledKey], isFalse);
      expect(applied.last.enabled, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('an admin sets the Quark default ($label)', (tester) async {
      settings.isAdmin.value = true;
      await pump(tester, size);

      final defaultSwitch = find.byKey(
        const ValueKey('settings_photo_map_default_enabled'),
      );
      await tester.ensureVisible(defaultSwitch);
      await tester.tap(defaultSwitch);
      await tester.pumpAndSettle();

      expect(defaults.enabled, isFalse);
      // This account never chose, so it follows the new default.
      expect(applied.last.enabled, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a failed load reads as a sentence, not an exception', (
    tester,
  ) async {
    failLoad = ApiException(500, 'Failed to fetch your photo map');
    await pump(tester, wideViewport);

    final error = tester.widget<Text>(
      find.byKey(const ValueKey('settings_photo_map_error')),
    );
    expect(error.data, Errors.message(failLoad, 'load the photo map settings'));
    expect(error.data, isNot(contains('ApiException')));
  });
}
