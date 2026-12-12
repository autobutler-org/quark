import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_markup_controller.dart';
import 'package:quark/pages/photo_markup_page.dart';
import 'package:quark/utils/error_text.dart';

import '../support/tap_target_guidelines.dart';

ui.Image _image() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const Rect.fromLTWH(0, 0, 400, 300),
    Paint()..color = const Color(0xFF7F7F7F),
  );
  return recorder.endRecording().toImageSync(400, 300);
}

/// #4196: the markup editor, as the viewer opens it.
void main() {
  const save = ValueKey('photo_edit_save');
  const saveCopy = ValueKey('photo_edit_save_copy');
  const cancel = ValueKey('photo_edit_cancel');
  const canvas = ValueKey('photo_markup_canvas');

  late List<bool> saves;
  late List<List<Map<String, Object?>>> sent;
  late Object? saveError;

  PhotoMarkupController controller(String relPath) => PhotoMarkupController(
    relPath: relPath,
    loadPreview: (path, {serial}) async => Uint8List(1),
    decode: (_) async => _image(),
    saveMarkup: (path, marks, {serial, asCopy = false}) async {
      saves.add(asCopy);
      sent.add(marks);
      final error = saveError;
      if (error != null) throw error;
      return asCopy ? 'Trip/beach (edited).jpg' : path;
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
    String relPath = 'Trip/beach.jpg',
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
                  builder: (_) => PhotoMarkupPage(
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

  /// Draws a pen line across the middle of the photo.
  Future<void> draw(WidgetTester tester) async {
    final center = tester.getCenter(find.byKey(canvas));
    final gesture = await tester.startGesture(center - const Offset(40, 0));
    for (var i = 0; i < 8; i++) {
      await gesture.moveBy(const Offset(10, 0));
    }
    await gesture.up();
    await tester.pumpAndSettle();
  }

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('draws, erases, undoes and fits the screen (${size.width})', (
      tester,
    ) async {
      await open(tester, size: size);
      await draw(tester);
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byKey(save)).bottom,
        lessThanOrEqualTo(size.height),
      );
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(save)).enabled,
        isTrue,
      );

      final eraser = find.byKey(const ValueKey('photo_markup_tool_eraser'));
      await tester.ensureVisible(eraser);
      await tester.tap(eraser);
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(find.byKey(canvas)));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(save)).enabled,
        isFalse,
      );

      final undo = find.byKey(const ValueKey('photo_markup_undo'));
      await tester.ensureVisible(undo);
      await tester.tap(undo);
      await tester.pumpAndSettle();
      expect(
        tester.widget<ButtonStyleButton>(find.byKey(save)).enabled,
        isTrue,
      );
    });
  }

  testWidgets('saves the marks over the photo and pops with its path', (
    tester,
  ) async {
    final popped = await open(tester);
    await draw(tester);
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(saves, [false]);
    expect(sent.single.single['tool'], 'pen');
    expect(popped.value, 'Trip/beach.jpg');
  });

  testWidgets('offers only the copy for a photo it cannot save over', (
    tester,
  ) async {
    final popped = await open(tester, relPath: 'Trip/beach.webp');
    expect(find.byKey(save), findsNothing);
    await draw(tester);
    await tester.tap(find.byKey(saveCopy));
    await tester.pumpAndSettle();
    expect(saves, [true]);
    expect(popped.value, 'Trip/beach (edited).jpg');
  });

  testWidgets('says why a save failed and stays open', (tester) async {
    saveError = ApiException(413, 'test');
    final popped = await open(tester);
    await draw(tester);
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoMarkupPage), findsOneWidget);
    expect(find.text(Errors.photoEditTooLarge), findsOneWidget);
    expect(popped.value, 'open');
  });

  testWidgets('asks before discarding changes', (tester) async {
    final popped = await open(tester);
    await draw(tester);
    await tester.tap(find.byKey(cancel));
    await tester.pumpAndSettle();
    expect(find.text('Discard your changes?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('photo_edit_discard_confirm')));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoMarkupPage), findsNothing);
    expect(popped.value, isNull);
    expect(saves, isEmpty);
  });
}
