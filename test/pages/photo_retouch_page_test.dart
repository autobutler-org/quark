import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_retouch_controller.dart';
import 'package:quark/pages/photo_retouch_page.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/tap_target_guidelines.dart';

ui.Image _image() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 400, 300),
    Paint()..color = const Color(0xFF7F7F7F),
  );
  return recorder.endRecording().toImageSync(400, 300);
}

/// #4207, #4513, #4514: the retouch editor, as the viewer opens it.
void main() {
  const save = ValueKey('photo_edit_save');
  const saveCopy = ValueKey('photo_edit_save_copy');
  const cancel = ValueKey('photo_edit_cancel');
  const canvas = ValueKey('photo_retouch_canvas');

  late List<bool> saves;
  late List<List<Map<String, Object?>>> sent;
  late Object? saveError;

  PhotoRetouchController controller(String relPath) => PhotoRetouchController(
    relPath: relPath,
    loadPreview: (path, {serial}) async => Uint8List(1),
    decode: (_) async => PhotoPixels(
      image: _image(),
      rgba: Uint8List(4 * 400 * 300),
      width: 400,
      height: 300,
    ),
    render: (photo, regions) async => photo.rgba,
    toImage: (rgba, w, h) async => _image(),
    findHealOffset: (photo, before, points, brush) async =>
        const ui.Offset(0.2, 0),
    saveRetouch: (path, regions, {serial, asCopy = false}) async {
      saves.add(asCopy);
      sent.add(regions);
      final error = saveError;
      if (error != null) throw error;
      return asCopy ? 'Trip/sign (edited).jpg' : path;
    },
  );

  setUp(() {
    saves = [];
    sent = [];
    saveError = null;
  });

  /// Opens the editor from a page that shows what it popped with.
  Future<ValueNotifier<String?>> open(
    WidgetTester tester, {
    String relPath = 'Trip/sign.jpg',
    Size size = wideViewport,
  }) async {
    setViewport(tester, size);
    final popped = ValueNotifier<String?>('open');
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              popped.value = await Navigator.of(context).push<String>(
                MaterialPageRoute(
                  builder: (_) => PhotoRetouchPage(
                    relPath: relPath,
                    controller: controller(relPath),
                  ),
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return popped;
  }

  /// Drags a rectangle across the middle of the photo.
  Future<void> drawRegion(WidgetTester tester) async {
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center - const Offset(40, 30));
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(10, 8));
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('draws, undoes and fits the screen (${size.width})', (
      tester,
    ) async {
      await open(tester, size: size);
      expect(find.byKey(const ValueKey('photo_retouch_warning')), findsWidgets);
      await drawRegion(tester);
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byKey(save)).bottom,
        lessThanOrEqualTo(size.height),
      );

      await tester.ensureVisible(
        find.byKey(const ValueKey('photo_retouch_undo')),
      );
      await tester.tap(find.byKey(const ValueKey('photo_retouch_undo')));
      await tester.pumpAndSettle();
      final saveButton = tester.widget<ButtonStyleButton>(find.byKey(save));
      expect(saveButton.enabled, isFalse);
    });
  }

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('clones: picks a source, paints, picks and removes the stroke '
        '(${size.width})', (tester) async {
      await open(tester, size: size);
      await tester.tap(
        find.byKey(const ValueKey('photo_retouch_effect_clone')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Tap the photo where to copy from.'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('photo_retouch_brush_size')),
        findsOneWidget,
      );

      final center = tester.getCenter(find.byKey(canvas));
      await tester.tapAt(center - const Offset(60, 0));
      await tester.pumpAndSettle();
      final gesture = await tester.startGesture(center);
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(6, 4));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final remove = find.byKey(const ValueKey('photo_retouch_remove'));
      await tester.tapAt(center + const Offset(12, 8));
      await tester.pumpAndSettle();
      await tester.ensureVisible(remove);
      expect(tester.widget<QuarkBarIconButton>(remove).onPressed, isNotNull);

      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      final stroke = sent.single.single;
      expect(stroke['effect'], 'clone');
      expect(stroke['shape'], 'stroke');
      expect((stroke['offset']! as Map)['x'], lessThan(0));
    });
  }

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('heals: brushes a spot, then drags its source elsewhere '
        '(${size.width})', (tester) async {
      await open(tester, size: size);
      await tester.tap(find.byKey(const ValueKey('photo_retouch_effect_heal')));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Brush over a spot to heal it'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('photo_retouch_pick_source')),
        findsNothing,
      );

      final rect = tester.getRect(find.byKey(canvas));
      final center = rect.center;
      final gesture = await tester.startGesture(center);
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(6, 3));
      }
      await gesture.up();
      await tester.pumpAndSettle();

      // Picking the heal shows its source ring, a fifth of the photo's width
      // to the right of where the stroke starts; dragging it moves the source.
      await tester.tapAt(center + const Offset(12, 6));
      await tester.pumpAndSettle();
      final remove = find.byKey(const ValueKey('photo_retouch_remove'));
      expect(tester.widget<QuarkBarIconButton>(remove).onPressed, isNotNull);
      final photoWidth = (rect.width - 32) < (rect.height - 32) * 4 / 3
          ? rect.width - 32
          : (rect.height - 32) * 4 / 3;
      final drag = await tester.startGesture(
        center + Offset(photoWidth * 0.2, 0),
      );
      for (var i = 0; i < 4; i++) {
        await drag.moveBy(Offset(0, photoWidth * 0.75 * 0.05));
      }
      await drag.up();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      final heal = sent.single.single;
      expect(heal['effect'], 'heal');
      expect(heal['shape'], 'stroke');
      final offset = heal['offset']! as Map;
      expect(offset['x'] as double, closeTo(0.2, 0.01));
      expect(offset['y'] as double, closeTo(0.2, 0.02));
    });
  }

  testWidgets('saves the drawn region over the photo and pops with its path', (
    tester,
  ) async {
    final popped = await open(tester);
    await drawRegion(tester);
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(saves, [false]);
    expect(sent.single, hasLength(1));
    expect(sent.single.single['effect'], 'blur');
    expect(popped.value, 'Trip/sign.jpg');
  });

  testWidgets('offers only the copy for a photo it cannot save over', (
    tester,
  ) async {
    final popped = await open(tester, relPath: 'Trip/sign.webp');
    expect(find.byKey(save), findsNothing);
    await drawRegion(tester);
    await tester.tap(find.byKey(saveCopy));
    await tester.pumpAndSettle();
    expect(saves, [true]);
    expect(popped.value, 'Trip/sign (edited).jpg');
  });

  testWidgets('a tapped region can be removed', (tester) async {
    await open(tester);
    await drawRegion(tester);
    final remove = find.byKey(const ValueKey('photo_retouch_remove'));
    expect(tester.widget<QuarkBarIconButton>(remove).onPressed, isNull);
    await tester.tapAt(tester.getCenter(find.byKey(canvas)));
    await tester.pumpAndSettle();
    await tester.ensureVisible(remove);
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(tester.widget<ButtonStyleButton>(find.byKey(save)).enabled, isFalse);
  });

  testWidgets('says why a save failed and stays open', (tester) async {
    saveError = ApiException(403, 'test');
    final popped = await open(tester);
    await drawRegion(tester);
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoRetouchPage), findsOneWidget);
    expect(find.byType(SnackBar), findsOneWidget);
    expect(popped.value, 'open');
  });

  testWidgets('shows unsupported-format message for camera RAW and HEIC', (
    tester,
  ) async {
    for (final path in ['Trip/IMG_001.CR2', 'Trip/IMG_001.heic']) {
      await open(tester, relPath: path);
      expect(find.text(Errors.photoEditUnsupportedFormat), findsOneWidget);
      await tester.tap(find.byKey(cancel));
      await tester.pumpAndSettle();
    }
  });

  for (final (status, expected) in [
    (415, Errors.photoEditUnsupportedFormat),
    (413, Errors.photoEditTooLarge),
  ]) {
    testWidgets('says why a save failed with $status', (tester) async {
      saveError = ApiException(status, 'test');
      await open(tester);
      await drawRegion(tester);
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(find.text(expected), findsOneWidget);
    });
  }

  testWidgets('asks before discarding changes', (tester) async {
    final popped = await open(tester);
    await drawRegion(tester);
    await tester.tap(find.byKey(cancel));
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_edit_discard_confirm')));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoRetouchPage), findsNothing);
    expect(popped.value, isNull);
    expect(saves, isEmpty);
  });

  testWidgets('hides the clone source ring when switching to heal', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('photo_retouch_effect_clone')));
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.byKey(canvas)));
    await tester.pumpAndSettle();
    expect(
      tester.widget<PhotoRetouchCanvas>(find.byType(PhotoRetouchCanvas)).source,
      isNotNull,
    );

    await tester.tap(find.byKey(const ValueKey('photo_retouch_effect_heal')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<PhotoRetouchCanvas>(find.byType(PhotoRetouchCanvas)).source,
      isNull,
    );
  });
}
