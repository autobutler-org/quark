import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/photo_markup_controller.dart';
import 'package:quark/pages/photo_markup_page.dart';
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

/// #4196: the markup editor, as the viewer opens it.
void main() {
  const save = ValueKey('photo_edit_save');
  const saveCopy = ValueKey('photo_edit_save_copy');
  const cancel = ValueKey('photo_edit_cancel');
  const canvas = ValueKey('photo_markup_canvas');

  late List<bool> saves;
  late List<List<Map<String, Object?>>> sent;
  late Object? saveError;
  late List<PhotoMarkupSignature> signatures;
  late Object? signatureError;
  late List<Map<String, dynamic>> kept;

  PhotoMarkupController controller(String relPath) => PhotoMarkupController(
    relPath: relPath,
    loadPreview: (path, {serial}) async => Uint8List(1),
    loadMarkup: (path, {serial}) async => kept,
    loadMarkupBase: (path, {serial}) async => Uint8List(1),
    decode: (_) async => _image(),
    saveMarkup: (path, marks, {serial, asCopy = false}) async {
      saves.add(asCopy);
      sent.add(marks);
      final error = saveError;
      if (error != null) throw error;
      return asCopy ? 'Trip/beach (edited).jpg' : path;
    },
    loadSignature: () async => null,
    saveSignatureTo: (signature) async {
      final error = signatureError;
      if (error != null) throw error;
      signatures.add(signature);
    },
  );

  setUp(() {
    saves = [];
    sent = [];
    saveError = null;
    signatures = [];
    signatureError = null;
    kept = [];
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

  // #4642: the saved signature.
  const pad = ValueKey('photo_signature_pad_area');
  const padSave = ValueKey('photo_signature_pad_save');
  const signatureTool = ValueKey('photo_markup_tool_signature');

  /// Signs the pad with one wavy stroke.
  Future<void> sign(WidgetTester tester) async {
    final center = tester.getCenter(find.byKey(pad));
    final gesture = await tester.startGesture(center - const Offset(50, 0));
    for (var i = 0; i < 10; i++) {
      await gesture.moveBy(Offset(10, i.isEven ? 5 : -5));
    }
    await gesture.up();
    await tester.pump();
  }

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('the first signature is drawn on the pad, then placed with a '
        'tap and saved as pen marks (${size.width})', (tester) async {
      await open(tester, size: size);
      await tester.ensureVisible(find.byKey(signatureTool));
      await tester.tap(find.byKey(signatureTool));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoSignaturePad), findsOneWidget);

      await sign(tester);
      await tester.tap(find.byKey(padSave));
      await tester.pumpAndSettle();
      expect(find.byType(PhotoSignaturePad), findsNothing);
      expect(signatures.single.strokes, hasLength(1));
      expect(find.text('Change signature'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tapAt(tester.getCenter(find.byKey(canvas)));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(save));
      await tester.pumpAndSettle();
      expect(sent.single.single['tool'], 'pen');
    });
  }

  testWidgets('says why a signature was not saved and keeps the pad open', (
    tester,
  ) async {
    signatureError = ApiException(500, 'test');
    await open(tester);
    await tester.ensureVisible(find.byKey(signatureTool));
    await tester.tap(find.byKey(signatureTool));
    await tester.pumpAndSettle();
    await sign(tester);
    await tester.tap(find.byKey(padSave));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoSignaturePad), findsOneWidget);
    expect(
      find.text(Errors.message(signatureError, 'save your signature')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('photo_signature_pad_cancel')));
    await tester.pumpAndSettle();
    expect(find.byType(PhotoSignaturePad), findsNothing);
    expect(find.text('Draw signature'), findsOneWidget);
  });

  testWidgets('reopens kept marks; erasing them all saves the original back', (
    tester,
  ) async {
    // #4644: a pen line across the middle, kept by an earlier save.
    kept = [
      {
        'tool': 'pen',
        'points': [
          {'x': 0.1, 'y': 0.5},
          {'x': 0.9, 'y': 0.5},
        ],
        'color': {'r': 229, 'g': 57, 'b': 53},
        'width': 0.02,
      },
    ];
    final popped = await open(tester);
    bool enabled(Key key) =>
        tester.widget<ButtonStyleButton>(find.byKey(key)).enabled;
    expect(enabled(save), isFalse, reason: 'nothing changed yet');

    final eraser = find.byKey(const ValueKey('photo_markup_tool_eraser'));
    await tester.ensureVisible(eraser);
    await tester.tap(eraser);
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(find.byKey(canvas)));
    await tester.pumpAndSettle();
    expect(enabled(save), isTrue);
    expect(enabled(saveCopy), isFalse, reason: 'a copy would hold no mark');

    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();
    expect(saves, [false]);
    expect(sent.single, isEmpty);
    expect(popped.value, 'Trip/beach.jpg');
  });

  for (final size in [narrowViewport, wideViewport]) {
    testWidgets('adds, changes, moves and saves a text box (${size.width})', (
      tester,
    ) async {
      await open(tester, size: size);
      final text = find.byKey(const ValueKey('photo_markup_tool_text'));
      await tester.ensureVisible(text);
      await tester.tap(text);
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('photo_markup_text_size')),
        findsOneWidget,
      );

      // Tap the photo's upper left to place a box there. The photo sits
      // fitted in the canvas, inside its padding.
      final room = tester
          .getRect(find.byKey(canvas))
          .deflate(PhotoMarkupCanvas.padding);
      final photo = Alignment.center.inscribe(
        applyBoxFit(
          BoxFit.contain,
          const Size(400, 300),
          room.size,
        ).destination,
        room,
      );
      await tester.tapAt(photo.topLeft + const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('Add text'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('photo_markup_text_field')),
        'Front door',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('photo_markup_text_submit')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Tap the box to change what it says.
      await tester.tapAt(photo.topLeft + const Offset(14, 16));
      await tester.pumpAndSettle();
      expect(find.text('Change text'), findsOneWidget);
      await tester.enterText(
        find.byKey(const ValueKey('photo_markup_text_field')),
        'Back gate',
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('photo_markup_text_submit')));
      await tester.pumpAndSettle();

      // Drag it toward the middle.
      final gesture = await tester.startGesture(
        photo.topLeft + const Offset(14, 16),
      );
      for (var i = 0; i < 6; i++) {
        await gesture.moveBy(const Offset(10, 8));
        await tester.pump();
      }
      await gesture.up();
      await tester.pumpAndSettle();

      final save = find.byKey(const ValueKey('photo_edit_save_copy'));
      await tester.tap(save);
      await tester.pumpAndSettle();
      final [mark] = sent.single;
      expect(mark['tool'], 'text');
      expect(mark['text'], 'Back gate');
      final [point] = mark['points']! as List<Object?>;
      expect((point! as Map)['x'], greaterThan(0.05));
      expect(tester.takeException(), isNull);
    });
  }
}
