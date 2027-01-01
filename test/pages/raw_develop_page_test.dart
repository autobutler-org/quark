import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/raw_develop_controller.dart';
import 'package:quark/pages/raw_develop_page.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/fake_thumbnail_store.dart';

// Valid 1x1 PNG so Image.memory renders cleanly in widget tests.
final _tinyPng = Uint8List.fromList([
  0x89,
  0x50,
  0x4e,
  0x47,
  0x0d,
  0x0a,
  0x1a,
  0x0a,
  0x00,
  0x00,
  0x00,
  0x0d,
  0x49,
  0x48,
  0x44,
  0x52,
  0x00,
  0x00,
  0x00,
  0x01,
  0x00,
  0x00,
  0x00,
  0x01,
  0x08,
  0x02,
  0x00,
  0x00,
  0x00,
  0x90,
  0x77,
  0x53,
  0xde,
  0x00,
  0x00,
  0x00,
  0x0c,
  0x49,
  0x44,
  0x41,
  0x54,
  0x08,
  0xd7,
  0x63,
  0xf8,
  0xcf,
  0xc0,
  0x00,
  0x00,
  0x03,
  0x01,
  0x01,
  0x00,
  0x18,
  0xdd,
  0x8d,
  0xb0,
  0x00,
  0x00,
  0x00,
  0x00,
  0x49,
  0x45,
  0x4e,
  0x44,
  0xae,
  0x42,
  0x60,
  0x82,
]);

void main() {
  testWidgets('develops RAW with Auto, saves recipe, and exports copy', (
    tester,
  ) async {
    RawDevelopRecipe? savedRecipe;
    String? poppedResult;
    final controller = RawDevelopController(
      relPath: 'photos/lake.nef',
      debounce: Duration.zero,
      loadState: (relPath, {serial}) async => (
        recipe: const RawDevelopRecipe(),
        hasRecipe: false,
        decoder: 'dcraw_emu',
      ),
      loadPreview: (relPath, recipe, {serial, maxSide = 1280}) async =>
          _tinyPng,
      autoDevelop: (relPath, {serial}) async => (
        recipe: const RawDevelopRecipe(
          exposure: 0.5,
          warmth: 0.25,
          highlights: 0.6,
        ),
        source: 'sensor',
      ),
      saveRecipeCall: (relPath, recipe, {serial}) async {
        savedRecipe = recipe;
        return recipe;
      },
      exportCopyCall: (relPath, recipe, {serial, destDir}) async =>
          (relPath: 'photos/lake (edited).jpg', source: 'sensor'),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                poppedResult = await Navigator.of(context).push<String>(
                  MaterialPageRoute(
                    builder: (_) => RawDevelopPage(
                      relPath: 'photos/lake.nef',
                      controller: controller,
                    ),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Brightness'), findsOneWidget);
    expect(find.text('Warmth'), findsOneWidget);
    expect(find.text('Bring back bright areas'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('raw_develop_auto')));
    await tester.pumpAndSettle();
    expect(find.text('+0.5'), findsOneWidget);
    expect(find.text('+25'), findsOneWidget);
    expect(find.text('60%'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('photo_edit_save_copy')));
    await tester.pumpAndSettle();
    expect(poppedResult, 'photos/lake (edited).jpg');
    expect(savedRecipe, isNull);
  });

  testWidgets(
    'Save persists recipe, pops relPath, and evicts cached thumbnails',
    (tester) async {
      RawDevelopRecipe? savedRecipe;
      String? poppedResult;
      final thumbs = FakeThumbnailStore.of(_tinyPng);
      ThumbnailCacheManager.instance = thumbs;
      final controller = RawDevelopController(
        relPath: 'photos/lake.dng',
        debounce: Duration.zero,
        loadState: (relPath, {serial}) async => (
          recipe: const RawDevelopRecipe(),
          hasRecipe: false,
          decoder: 'dcraw_emu',
        ),
        loadPreview: (relPath, recipe, {serial, maxSide = 1280}) async =>
            _tinyPng,
        autoDevelop: (relPath, {serial}) async =>
            (recipe: const RawDevelopRecipe(exposure: 0.75), source: 'sensor'),
        saveRecipeCall: (relPath, recipe, {serial}) async {
          savedRecipe = recipe;
          return recipe;
        },
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  poppedResult = await Navigator.of(context).push<String>(
                    MaterialPageRoute(
                      builder: (_) => RawDevelopPage(
                        relPath: 'photos/lake.dng',
                        controller: controller,
                      ),
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('raw_develop_auto')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
      await tester.pumpAndSettle();
      expect(savedRecipe, const RawDevelopRecipe(exposure: 0.75));
      expect(poppedResult, 'photos/lake.dng');
      expect(thumbs.removed, isNotEmpty);
    },
  );
}
