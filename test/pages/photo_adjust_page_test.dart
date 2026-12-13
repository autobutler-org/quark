import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_adjust_controller.dart';
import 'package:quark/controllers/photo_edit_clipboard.dart';
import 'package:quark/pages/photo_adjust_page.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A 1 × 1 PNG standing in for the Quark's preview.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=',
);

void main() {
  late List<({Map<String, Object> adjustments, bool asCopy})> saves;
  final warm = PhotoPreset(
    id: 'warm',
    name: 'Warm',
    adjustments: const PhotoAdjustments().withValue(PhotoAdjustment.tint, 0.2),
  );

  PhotoAdjustController controller({String relPath = 'Trip/a.jpg'}) =>
      PhotoAdjustController(
        relPath: relPath,
        loadPreview:
            (relPath, adjustments, {String? serial, int maxSide = 0}) async =>
                Uint8List.fromList(_png),
        saveAdjustments:
            (
              relPath,
              adjustments, {
              String? serial,
              bool asCopy = false,
            }) async {
              saves.add((adjustments: adjustments, asCopy: asCopy));
              return asCopy ? 'Trip/a (edited).jpg' : relPath;
            },
        debounce: Duration.zero,
        listPresets: () async => [warm],
      );

  setUp(() => saves = []);

  /// Pushes the page over a home screen and returns what it pops with.
  Future<List<String?>> open(
    WidgetTester tester,
    PhotoAdjustController controller,
    Size size,
  ) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final popped = <String?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => popped.add(
              await Navigator.of(context).push<String>(
                MaterialPageRoute(
                  builder: (_) => PhotoAdjustPage(
                    relPath: controller.relPath,
                    controller: controller,
                  ),
                ),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return popped;
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    final label = size.width < 600 ? 'narrow' : 'wide';

    testWidgets('previews, then saves over the photo ($label)', (tester) async {
      final c = controller();
      final popped = await open(tester, c, size);
      expect(
        find.byKey(const ValueKey('photo_adjust_preview')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      c.setAdjustments(
        const PhotoAdjustments().withValue(PhotoAdjustment.blacks, -0.2),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
      await tester.pumpAndSettle();

      expect(saves.single.asCopy, isFalse);
      expect(saves.single.adjustments['blacks'], -0.2);
      expect(popped, ['Trip/a.jpg']);
    });
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    final label = size.width < 600 ? 'narrow' : 'wide';
    testWidgets(
      'a channel picked and a curve point placed are saved ($label)',
      (tester) async {
        final c = controller();
        await open(tester, c, size);

        final red = find.byKey(
          const ValueKey('photo_adjust_channel_curves_red'),
        );
        await tester.ensureVisible(red);
        await tester.pumpAndSettle();
        await tester.tap(red);
        await tester.pumpAndSettle();
        expect(c.channels[PhotoAdjustmentGroup.curves], PhotoChannel.red);

        final square = find.byKey(const ValueKey('photo_curve_editor'));
        await tester.ensureVisible(square);
        await tester.pumpAndSettle();
        final area = tester.getRect(square).deflate(PhotoCurveEditor.margin);
        await tester.tapAt(
          area.topLeft + Offset(area.width / 2, area.height / 4),
        );
        await tester.pumpAndSettle();
        expect(c.historyLabels, ['Start', 'Curve Red']);
        expect(tester.takeException(), isNull);

        await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
        await tester.pumpAndSettle();
        final curves = saves.single.adjustments['curves']! as Map;
        expect(curves.keys, ['red']);
        expect((curves['red'] as List), hasLength(3));
      },
    );
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    final label = size.width < 600 ? 'narrow' : 'wide';
    testWidgets('a color band picked and shifted is saved ($label)', (
      tester,
    ) async {
      final c = controller();
      await open(tester, c, size);

      final blue = find.byKey(const ValueKey('photo_hsl_band_blue'));
      await tester.ensureVisible(blue);
      await tester.pumpAndSettle();
      await tester.tap(blue);
      await tester.pumpAndSettle();
      expect(c.hslBand, PhotoColorBand.blue);

      // The slider's left end is -1.
      final slider = find.byKey(const ValueKey('photo_hsl_saturation'));
      await tester.ensureVisible(slider);
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getTopLeft(slider) + const Offset(2, 12));
      await tester.pumpAndSettle();
      expect(c.historyLabels, ['Start', 'HSL Blue']);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
      await tester.pumpAndSettle();
      final hsl = saves.single.adjustments['hsl']! as Map;
      expect(hsl.keys, ['blue']);
      expect((hsl['blue'] as Map)['saturation'], -1);
    });
  }

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    final label = size.width < 600 ? 'narrow' : 'wide';
    testWidgets('noise reduction and grain set are saved ($label)', (
      tester,
    ) async {
      final c = controller();
      await open(tester, c, size);

      // The right end of an amount is 1.
      for (final key in ['noiseLuminance', 'grainAmount']) {
        final slider = find.byKey(ValueKey('photo_adjust_slider_$key'));
        await tester.ensureVisible(slider);
        await tester.pumpAndSettle();
        await tester.tapAt(tester.getTopRight(slider) + const Offset(-2, 12));
        await tester.pumpAndSettle();
        c.endAdjusting();
      }
      expect(c.historyLabels, ['Start', 'Luminance noise 100', 'Grain 100']);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('photo_edit_save')));
      await tester.pumpAndSettle();
      expect(saves.single.adjustments['noiseLuminance'], 1);
      expect(saves.single.adjustments['grainAmount'], 1);
      expect(saves.single.adjustments['sharpenAmount'], 0);
    });
  }

  testWidgets('a HEIC offers only Save as copy', (tester) async {
    final c = controller(relPath: 'Trip/a.heic');
    final popped = await open(tester, c, const Size(1280, 800));
    expect(find.byKey(const ValueKey('photo_edit_save')), findsNothing);

    c.setAdjustments(
      const PhotoAdjustments().withValue(PhotoAdjustment.vibrance, 0.4),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('photo_edit_save_copy')));
    await tester.pumpAndSettle();
    expect(saves.single.asCopy, isTrue);
    expect(popped, ['Trip/a (edited).jpg']);
  });

  testWidgets('Cancel with changes asks before discarding them', (
    tester,
  ) async {
    final c = controller();
    final popped = await open(tester, c, const Size(1280, 800));
    c.setAdjustments(
      const PhotoAdjustments().withValue(PhotoAdjustment.tint, 0.1),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('photo_edit_cancel')));
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_edit_discard_confirm')));
    await tester.pumpAndSettle();
    expect(popped, [null]);
    expect(saves, isEmpty);
  });

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    final label = size.width < 600 ? 'narrow' : 'wide';
    testWidgets('undo, redo, history and presets fit and work ($label)', (
      tester,
    ) async {
      final c = controller();
      await open(tester, c, size);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('photo_preset_warm')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('photo_preset_warm')));
      await tester.pumpAndSettle();
      expect(c.adjustments, warm.adjustments);
      expect(c.historyLabels, ['Start', 'Preset Warm']);

      await tester.tap(find.byKey(const ValueKey('photo_edit_undo')));
      await tester.pumpAndSettle();
      expect(c.hasChanges, isFalse);
      await tester.tap(find.byKey(const ValueKey('photo_edit_redo')));
      await tester.pumpAndSettle();
      expect(c.adjustments, warm.adjustments);

      await tester.tap(find.byKey(const ValueKey('photo_edit_show_original')));
      await tester.pumpAndSettle();
      expect(c.showingOriginal, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Ctrl+Z, Ctrl+Shift+Z and backslash', (tester) async {
    final c = controller();
    await open(tester, c, const Size(1280, 800));
    c.applyPreset(warm);
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(c.hasChanges, isFalse);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(c.adjustments, warm.adjustments);

    await tester.sendKeyEvent(LogicalKeyboardKey.backslash);
    await tester.pumpAndSettle();
    expect(c.showingOriginal, isTrue);
  });

  for (final size in const [Size(360, 640), Size(1280, 800)]) {
    final label = size.width < 600 ? 'narrow' : 'wide';
    testWidgets('Auto sets and shows the levels, and Copy edits copies them '
        '($label)', (tester) async {
      final clipboard = PhotoEditClipboard();
      final c = PhotoAdjustController(
        relPath: 'Trip/a.jpg',
        loadPreview:
            (relPath, adjustments, {String? serial, int maxSide = 0}) async =>
                Uint8List.fromList(_png),
        saveAdjustments:
            (
              relPath,
              adjustments, {
              String? serial,
              bool asCopy = false,
            }) async => relPath,
        debounce: Duration.zero,
        listPresets: () async => const [],
        autoAdjust: (relPath, {String? serial}) async =>
            const PhotoAdjustments().withLevel(
              PhotoChannel.rgb,
              const PhotoLevel(black: 0.2, white: 0.75, gamma: 1.22),
            ),
        clipboard: clipboard,
      );
      await open(tester, c, size);

      await tester.tap(find.byKey(const ValueKey('photo_adjust_auto')));
      await tester.pumpAndSettle();
      expect(c.isAutoOn, isTrue);
      expect(
        find.text('Auto set RGB black 51, white 191, gamma 1.22'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('photo_adjust_copy_edits')));
      await tester.pumpAndSettle();
      expect(clipboard.value, c.adjustments);
      expect(find.textContaining('Copied the edits'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
