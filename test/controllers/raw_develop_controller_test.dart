import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/raw_develop_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  final sampleBytes = Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]);
  final neutralBytes = Uint8List.fromList([0xff, 0xd8, 0x00, 0xd9]);

  test(
    'loads saved recipe, previews it, and supports undo/redo and Show original',
    () async {
      const saved = RawDevelopRecipe(exposure: 0.5, warmth: 0.2);
      final previewed = <RawDevelopRecipe>[];
      final controller = RawDevelopController(
        relPath: 'trips/sunset.nef',
        debounce: Duration.zero,
        loadState: (relPath, {serial}) async =>
            (recipe: saved, hasRecipe: true, decoder: 'dcraw_emu'),
        loadPreview: (relPath, recipe, {serial, maxSide = 1280}) async {
          previewed.add(recipe);
          return recipe.isIdentity ? neutralBytes : sampleBytes;
        },
      );

      await controller.load();
      expect(controller.recipe, saved);
      expect(controller.savedRecipe, saved);
      expect(controller.decoder, 'dcraw_emu');
      expect(controller.hasUnsavedChanges, isFalse);
      expect(controller.canFinish, isTrue);
      expect(controller.preview, sampleBytes);
      expect(previewed, [saved]);

      // Dragging Brightness collapses into one undo step until endAdjusting.
      controller.setRecipe(saved.copyWith(exposure: 0.75));
      controller.setRecipe(saved.copyWith(exposure: 1.0));
      controller.endAdjusting();
      expect(controller.hasUnsavedChanges, isTrue);
      expect(controller.canUndo, isTrue);
      expect(controller.recipe.exposure, 1.0);

      controller.undo();
      expect(controller.recipe, saved);
      expect(controller.canRedo, isTrue);

      controller.redo();
      expect(controller.recipe.exposure, 1.0);

      // Show original fetches neutral preview lazily.
      controller.setShowingOriginal(true);
      await Future<void>.delayed(Duration.zero);
      expect(controller.showingOriginal, isTrue);
      expect(controller.shownPreview, neutralBytes);

      controller.dispose();
    },
  );

  test(
    'toggleAuto applies computed values and restores previous recipe on second tap',
    () async {
      const autoRecipe = RawDevelopRecipe(
        exposure: 0.4,
        warmth: 0.15,
        highlights: 0.5,
      );
      var autoCalls = 0;
      final controller = RawDevelopController(
        relPath: 'trips/sunset.cr3',
        debounce: Duration.zero,
        loadState: (relPath, {serial}) async => (
          recipe: const RawDevelopRecipe(),
          hasRecipe: false,
          decoder: 'dcraw_emu',
        ),
        loadPreview: (relPath, recipe, {serial, maxSide = 1280}) async =>
            sampleBytes,
        autoDevelop: (relPath, {serial}) async {
          autoCalls++;
          return (recipe: autoRecipe, source: 'sensor');
        },
      );

      await controller.load();
      expect(await controller.toggleAuto(), isTrue);
      expect(autoCalls, 1);
      expect(controller.isAutoOn, isTrue);
      expect(controller.recipe, autoRecipe);

      // Second tap puts back the previous recipe without re-calling auto.
      expect(await controller.toggleAuto(), isTrue);
      expect(autoCalls, 1);
      expect(controller.isAutoOn, isFalse);
      expect(controller.recipe, const RawDevelopRecipe());

      controller.dispose();
    },
  );

  test(
    'saveRecipe updates savedRecipe and exportCopy returns copy path',
    () async {
      RawDevelopRecipe? savedOnServer;
      RawDevelopRecipe? exportedRecipe;
      final controller = RawDevelopController(
        relPath: 'trips/mountain.arw',
        serial: 'USB1',
        debounce: Duration.zero,
        loadState: (relPath, {serial}) async => (
          recipe: const RawDevelopRecipe(),
          hasRecipe: false,
          decoder: 'dcraw_emu',
        ),
        loadPreview: (relPath, recipe, {serial, maxSide = 1280}) async =>
            sampleBytes,
        saveRecipeCall: (relPath, recipe, {serial}) async {
          expect(serial, 'USB1');
          savedOnServer = recipe;
          return recipe;
        },
        exportCopyCall: (relPath, recipe, {serial, destDir}) async {
          exportedRecipe = recipe;
          return (relPath: 'trips/mountain (edited).jpg', source: 'sensor');
        },
      );

      await controller.load();
      const edited = RawDevelopRecipe(exposure: -0.5, highlights: 0.8);
      controller.setRecipe(edited);
      expect(controller.hasUnsavedChanges, isTrue);

      await controller.saveRecipe();
      expect(savedOnServer, edited);
      expect(controller.hasUnsavedChanges, isFalse);

      final copyPath = await controller.exportCopy();
      expect(exportedRecipe, edited);
      expect(copyPath, 'trips/mountain (edited).jpg');

      controller.dispose();
    },
  );

  test(
    'coalesces rapid preview updates to one in-flight call at a time',
    () async {
      final first = Completer<Uint8List>();
      final requested = <double>[];
      final controller = RawDevelopController(
        relPath: 'trips/bird.dng',
        debounce: Duration.zero,
        loadState: (relPath, {serial}) async => (
          recipe: const RawDevelopRecipe(),
          hasRecipe: false,
          decoder: 'preview',
        ),
        loadPreview: (relPath, recipe, {serial, maxSide = 1280}) {
          requested.add(recipe.exposure);
          if (requested.length == 1) return first.future;
          return Future.value(sampleBytes);
        },
      );

      unawaited(controller.load());
      await Future<void>.delayed(Duration.zero);
      expect(requested, [0.0]);

      // While first preview is in flight, move slider twice.
      controller.setRecipe(const RawDevelopRecipe(exposure: 0.5));
      controller.setRecipe(const RawDevelopRecipe(exposure: 1.0));
      expect(requested, [0.0]);

      // Finishing the first jumps straight to the latest (1.0), skipping 0.5.
      first.complete(sampleBytes);
      await Future<void>.delayed(Duration.zero);
      expect(requested, [0.0, 1.0]);

      controller.dispose();
    },
  );

  test('Errors.rawDevelop maps 413, 422, and 503 to plain-language copy', () {
    expect(
      Errors.rawDevelop(ApiException(413, 'too big'), 'develop the RAW photo'),
      Errors.rawTooLarge,
    );
    expect(
      Errors.rawDevelop(ApiException(422, 'not raw'), 'develop the RAW photo'),
      Errors.notRawPhoto,
    );
    expect(
      Errors.rawDevelop(ApiException(503, 'busy'), 'develop the RAW photo'),
      Errors.rawDevelopBusy,
    );
  });
}
