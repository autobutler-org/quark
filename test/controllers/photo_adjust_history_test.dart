import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_adjust_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The editor's workflow around the sliders (#4205): history, the original
/// to compare against, and presets.
void main() {
  late List<Map<String, Object>> previewed;
  late List<PhotoPreset> stored;

  PhotoAdjustController controller() => PhotoAdjustController(
    relPath: 'Trip/a.jpg',
    // Each preview's one byte says how many came before it, so a test can
    // tell which one is showing.
    loadPreview:
        (relPath, adjustments, {String? serial, int maxSide = 0}) async {
          previewed.add(adjustments);
          return Uint8List.fromList([previewed.length]);
        },
    saveAdjustments:
        (relPath, adjustments, {String? serial, bool asCopy = false}) async =>
            relPath,
    debounce: Duration.zero,
    listPresets: () async => List.of(stored),
    createPreset: (name, adjustments) async {
      final preset = PhotoPreset(
        id: 'p${stored.length}',
        name: name,
        adjustments: adjustments,
      );
      stored.add(preset);
      return preset;
    },
    renamePresetCall: (id, name) async {
      final i = stored.indexWhere((p) => p.id == id);
      return stored[i] = stored[i].renamed(name);
    },
    deletePresetCall: (id) async => stored.removeWhere((p) => p.id == id),
  );

  setUp(() {
    previewed = [];
    stored = [];
  });

  PhotoAdjustments set(PhotoAdjustment adjustment, double value) =>
      const PhotoAdjustments().withValue(adjustment, value);

  group('history', () {
    test('names each step after what changed', () {
      final c = controller();
      expect(c.historyLabels, [PhotoAdjustController.startLabel]);
      expect(c.canUndo, isFalse);

      c.setAdjustments(set(PhotoAdjustment.shadows, 0.3));
      c.endAdjusting();
      c.setAdjustments(c.adjustments.withValue(PhotoAdjustment.tint, -0.05));
      c.endAdjusting();
      c.setAdjustments(const PhotoAdjustments());

      expect(c.historyLabels, ['Start', 'Shadows +30', 'Tint -5', 'Reset']);
      expect(c.historyIndex, 3);
      expect(c.canUndo, isTrue);
      expect(c.canRedo, isFalse);
    });

    test('names detail and effects steps, an amount without a sign', () {
      final c = controller();
      c.setAdjustments(set(PhotoAdjustment.sharpenAmount, 0.4));
      c.endAdjusting();
      c.setAdjustments(
        c.adjustments.withValue(PhotoAdjustment.vignetteMidpoint, 0.2),
      );
      c.endAdjusting();
      c.setAdjustments(c.adjustments.withValue(PhotoAdjustment.grainSize, -1));

      expect(c.historyLabels, [
        'Start',
        'Sharpening 40',
        'Vignette midpoint +20',
        'Grain size -100',
      ]);
    });

    test('a drag is one step until the slider is let go', () {
      final c = controller();
      for (final v in [0.1, 0.2, 0.3]) {
        c.setAdjustments(set(PhotoAdjustment.whites, v));
      }
      expect(c.historyLabels, ['Start', 'Whites +30']);
      c.endAdjusting();
      c.setAdjustments(set(PhotoAdjustment.whites, 0.4));
      expect(c.historyLabels, ['Start', 'Whites +30', 'Whites +40']);
    });

    test('names color band steps after their band', () {
      final c = controller();
      for (final v in [0.1, 0.2]) {
        c.setAdjustments(
          c.adjustments.withHsl(PhotoColorBand.blue, PhotoHsl(luminance: -v)),
        );
      }
      c.endAdjusting();
      c.setAdjustments(
        c.adjustments.withHsl(
          PhotoColorBand.green,
          const PhotoHsl(saturation: -1),
        ),
      );
      c.endAdjusting();
      c.setHslBand(PhotoColorBand.green);

      expect(c.historyLabels, ['Start', 'HSL Blue', 'HSL Green']);
      expect(c.hslBand, PhotoColorBand.green);
      c.undo();
      expect(c.adjustments.hsl(PhotoColorBand.green), const PhotoHsl());
      expect(c.adjustments.hsl(PhotoColorBand.blue).luminance, -0.2);
    });

    test('names levels and curve steps after their channel', () {
      final c = controller();
      var curve = PhotoCurve.identity.withPoint(const Offset(0.5, 0.52));
      c.setAdjustments(c.adjustments.withCurve(PhotoChannel.rgb, curve));
      c.endAdjusting();
      // A curve point dragged is one step.
      for (final y in [0.55, 0.6, 0.65]) {
        curve = curve.withPointMoved(1, Offset(0.5, y));
        c.setAdjustments(c.adjustments.withCurve(PhotoChannel.rgb, curve));
      }
      c.endAdjusting();
      for (final black in [0.05, 0.1]) {
        c.setAdjustments(
          c.adjustments.withLevel(PhotoChannel.red, PhotoLevel(black: black)),
        );
      }
      c.endAdjusting();

      expect(c.historyLabels, [
        'Start',
        'Curve RGB',
        'Curve RGB',
        'Levels Red',
      ]);
      expect(c.adjustments.level(PhotoChannel.red).black, 0.1);
      c.undo();
      expect(c.adjustments.level(PhotoChannel.red), const PhotoLevel());
      expect(
        c.adjustments.curve(PhotoChannel.rgb).at(0.5),
        closeTo(0.65, 1e-9),
      );
    });

    test('picking a channel is not a step', () {
      final c = controller();
      var notified = 0;
      c.addListener(() => notified++);
      c.setChannel(PhotoAdjustmentGroup.curves, PhotoChannel.green);
      c.setChannel(PhotoAdjustmentGroup.curves, PhotoChannel.green);
      expect(c.channels, {PhotoAdjustmentGroup.curves: PhotoChannel.green});
      expect(notified, 1);
      expect(c.historyLabels, ['Start']);
    });

    test('a different slider starts a new step mid-drag', () {
      final c = controller();
      c.setAdjustments(set(PhotoAdjustment.whites, 0.2));
      c.setAdjustments(c.adjustments.withValue(PhotoAdjustment.blacks, 0.1));
      expect(c.historyLabels, ['Start', 'Whites +20', 'Blacks +10']);
    });

    test('undo past every step returns to the opening state, and redo '
        'replays them', () {
      final c = controller();
      final steps = <PhotoAdjustments>[const PhotoAdjustments()];
      for (final (adjustment, value) in [
        (PhotoAdjustment.highlights, -0.4),
        (PhotoAdjustment.vibrance, 0.25),
        (PhotoAdjustment.localContrast, 0.6),
      ]) {
        c.setAdjustments(c.adjustments.withValue(adjustment, value));
        c.endAdjusting();
        steps.add(c.adjustments);
      }

      for (var i = steps.length - 2; i >= 0; i--) {
        c.undo();
        expect(c.adjustments, steps[i]);
      }
      expect(c.adjustments.isIdentity, isTrue);
      expect(c.hasChanges, isFalse);
      expect(c.canUndo, isFalse);
      c.undo(); // Nothing left to undo.
      expect(c.historyIndex, 0);

      for (var i = 1; i < steps.length; i++) {
        c.redo();
        expect(c.adjustments, steps[i]);
      }
      expect(c.canRedo, isFalse);
    });

    test('a change after an undo replaces the steps ahead', () {
      final c = controller();
      c.setAdjustments(set(PhotoAdjustment.shadows, 0.3));
      c.endAdjusting();
      c.setAdjustments(c.adjustments.withValue(PhotoAdjustment.tint, 0.2));
      c.endAdjusting();
      c.undo();
      c.setAdjustments(c.adjustments.withValue(PhotoAdjustment.blacks, 0.1));
      expect(c.historyLabels, ['Start', 'Shadows +30', 'Blacks +10']);
      expect(c.canRedo, isFalse);
    });

    test('tapping a step goes to it, and an undone drag does not reopen', () {
      final c = controller();
      c.setAdjustments(set(PhotoAdjustment.shadows, 0.3));
      c.endAdjusting();
      c.setAdjustments(c.adjustments.withValue(PhotoAdjustment.tint, 0.2));
      c.goToStep(1);
      expect(c.adjustments, set(PhotoAdjustment.shadows, 0.3));
      c.goToStep(0);
      expect(c.adjustments.isIdentity, isTrue);
      c.goToStep(2);
      expect(c[PhotoAdjustment.tint], 0.2);
      // The tint drag closed when the step changed under it: a new tint
      // move after going back is a step of its own.
      c.goToStep(1);
      c.setAdjustments(c.adjustments.withValue(PhotoAdjustment.tint, 0.5));
      expect(c.historyLabels, ['Start', 'Shadows +30', 'Tint +50']);
    });

    test('each step previews what it leaves', () async {
      final c = controller();
      c.setAdjustments(set(PhotoAdjustment.shadows, 0.3));
      await pumpEventQueue();
      c.undo();
      await pumpEventQueue();
      expect(previewed.last, const PhotoAdjustments().toJson());
    });
  });

  group('presets', () {
    test('loads, saves, renames and deletes', () async {
      stored = [
        PhotoPreset(
          id: 'warm',
          name: 'Warm',
          adjustments: set(PhotoAdjustment.tint, 0.2),
        ),
      ];
      final c = controller();
      await c.loadPresets();
      expect(c.presets.map((p) => p.name), ['Warm']);

      c.setAdjustments(set(PhotoAdjustment.shadows, 0.3));
      await c.savePreset('Lift');
      expect(stored.last.adjustments, set(PhotoAdjustment.shadows, 0.3));
      expect(c.presets.map((p) => p.name), ['Warm', 'Lift']);

      await c.renamePreset(c.presets.first, 'Golden');
      expect(c.presets.map((p) => p.name), ['Golden', 'Lift']);
      await c.deletePreset(c.presets.first);
      expect(c.presets.map((p) => p.name), ['Lift']);
    });

    test('applying one is a step the sliders move on from', () {
      final c = controller();
      final warm = PhotoPreset(
        id: 'warm',
        name: 'Warm',
        adjustments: set(PhotoAdjustment.tint, 0.2),
      );
      c.setAdjustments(set(PhotoAdjustment.shadows, 0.3));
      c.endAdjusting();
      c.applyPreset(warm);
      expect(c.adjustments, warm.adjustments);
      c.setAdjustments(c.adjustments.withValue(PhotoAdjustment.vibrance, 0.1));
      expect(c.historyLabels, [
        'Start',
        'Shadows +30',
        'Preset Warm',
        'Vibrance +10',
      ]);
      c.undo();
      c.undo();
      expect(c.adjustments, set(PhotoAdjustment.shadows, 0.3));
    });

    test('a failed load keeps the error for the page', () async {
      final c = PhotoAdjustController(
        relPath: 'a.jpg',
        listPresets: () async => throw Exception('offline'),
      );
      await c.loadPresets();
      expect(c.presetsError, isNotNull);
      expect(c.presetsLoading, isFalse);
    });
  });

  group('before and after', () {
    test('shows the opening preview while held, then the edit', () async {
      final c = controller();
      await c.load();
      final original = c.preview;
      c.setAdjustments(set(PhotoAdjustment.shadows, 0.3));
      await pumpEventQueue();
      final edited = c.preview;
      expect(edited, isNot(original));

      c.setShowingOriginal(true);
      expect(c.shownPreview, original);
      c.setShowingOriginal(false);
      expect(c.shownPreview, edited);
      c.toggleOriginal();
      expect(c.showingOriginal, isTrue);
      // The original was drawn at load: nothing more is asked for.
      expect(previewed, hasLength(2));
    });

    test('draws the original when the session never previewed it', () async {
      final c = controller();
      c.setAdjustments(set(PhotoAdjustment.shadows, 0.3));
      await pumpEventQueue();
      c.setShowingOriginal(true);
      await pumpEventQueue();
      expect(previewed.last, const PhotoAdjustments().toJson());
      expect(c.shownPreview, isNot(c.preview));
    });
  });
}

extension on PhotoAdjustController {
  double operator [](PhotoAdjustment adjustment) => adjustments[adjustment];
}
