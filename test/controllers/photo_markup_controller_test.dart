import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_markup_controller.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

ui.Image _image() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 4, 4),
    ui.Paint()..color = const ui.Color(0xFF7F7F7F),
  );
  return recorder.endRecording().toImageSync(4, 4);
}

/// #4196: the markup editor's marks, history and save.
void main() {
  late List<(List<Map<String, Object?>>, bool)> saves;
  late List<PhotoMarkupSignature> signaturesSaved;
  late List<Map<String, dynamic>> kept;
  var loads = 0;
  var baseLoads = 0;

  PhotoMarkupController make({
    String relPath = 'Trip/beach.jpg',
    PhotoMarkupSignature? saved,
    Object? signatureError,
  }) => PhotoMarkupController(
    relPath: relPath,
    loadPreview: (path, {serial}) async {
      loads++;
      return Uint8List(1);
    },
    loadMarkup: (path, {serial}) async => kept,
    loadMarkupBase: (path, {serial}) async {
      baseLoads++;
      return Uint8List(1);
    },
    decode: (_) async => _image(),
    saveMarkup: (path, marks, {serial, asCopy = false}) async {
      saves.add((marks, asCopy));
      return asCopy ? 'Trip/beach (edited).jpg' : path;
    },
    loadSignature: () async => saved,
    saveSignatureTo: (signature) async {
      if (signatureError != null) throw signatureError;
      signaturesSaved.add(signature);
    },
  );

  const line = [ui.Offset(0.1, 0.1), ui.Offset(0.4, 0.4)];
  const box = [ui.Offset(0.5, 0.5), ui.Offset(0.9, 0.9)];

  setUp(() {
    saves = [];
    signaturesSaved = [];
    kept = [];
    loads = 0;
    baseLoads = 0;
  });

  test('loads the preview', () async {
    final c = make();
    await c.load();
    expect(c.preview, isNotNull);
    expect(c.loadError, isNull);
    c.dispose();
  });

  test('refuses a photo the Quark cannot decode without fetching it', () async {
    final c = make(relPath: 'Trip/IMG_1.heic');
    await c.load();
    expect(loads, 0);
    expect(
      Errors.photoEdit(c.loadError!, 'load the photo'),
      Errors.photoEditUnsupportedFormat,
    );
    c.dispose();
  });

  test('a mark drawn with pressure keeps it, and saves it', () async {
    final c = make();
    await c.load();
    c.addMark(line, [0.3, 0.9]);
    expect(c.marks.single.pressures, [0.3, 0.9]);
    await c.save(asCopy: false);
    expect(saves.single.$1.single['pressures'], [0.3, 0.9]);
    c.dispose();
  });

  test('each mark uses the tool, color and width set when drawn', () async {
    final c = make();
    await c.load();
    c
      ..setColor(PhotoMarkupMark.palette[3])
      ..setWidth(0.02)
      ..addMark(line)
      ..setTool(PhotoMarkupTool.rectangle)
      ..addMark(box);
    expect(c.marks, [
      PhotoMarkupMark(
        tool: PhotoMarkupTool.pen,
        points: line,
        color: PhotoMarkupMark.palette[3],
        width: 0.02,
      ),
      PhotoMarkupMark(
        tool: PhotoMarkupTool.rectangle,
        points: box,
        color: PhotoMarkupMark.palette[3],
        width: 0.02,
      ),
    ]);
    expect(c.hasChanges, isTrue);
    c.dispose();
  });

  test('drawing and erasing are steps that undo and redo walk', () async {
    final c = make();
    await c.load();
    c
      ..addMark(line)
      ..addMark(box)
      ..erase(0);
    expect(c.marks.single.points, box);
    c.undo();
    expect(c.marks, hasLength(2));
    c.undo();
    c.undo();
    expect(c.marks, isEmpty);
    expect(c.canUndo, isFalse);
    expect(c.hasChanges, isFalse);
    c.redo();
    expect(c.marks.single.points, line);
    // A new mark after an undo drops what was ahead.
    c.addMark(box);
    expect(c.canRedo, isFalse);
    expect(c.marks, hasLength(2));
    c.dispose();
  });

  test('the eraser draws nothing', () async {
    final c = make();
    await c.load();
    c
      ..setTool(PhotoMarkupTool.eraser)
      ..addMark(line);
    expect(c.marks, isEmpty);
    c.dispose();
  });

  test('saves the marks as JSON, over the photo or as a copy', () async {
    final c = make();
    await c.load();
    c.addMark(line);
    expect(await c.save(asCopy: false), 'Trip/beach.jpg');
    expect(await c.save(asCopy: true), 'Trip/beach (edited).jpg');
    expect(saves.map((s) => s.$2), [false, true]);
    expect(saves.first.$1.single['tool'], 'pen');
    expect(c.isSaving, isFalse);
    c.dispose();
  });

  test('saves over a JPEG or a PNG only', () {
    expect(make(relPath: 'a/b.PNG').canSaveOver, isTrue);
    expect(make(relPath: 'a/b.webp').canSaveOver, isFalse);
  });

  // #4642: the saved signature.
  const signature = PhotoMarkupSignature(
    strokes: [
      [ui.Offset(0, 0.5), ui.Offset(1, 0.5)],
      [ui.Offset(0.5, 0)],
    ],
    aspect: 2,
  );

  test('loads the saved signature beside the preview', () async {
    final c = make(saved: signature);
    await c.load();
    await pumpEventQueue();
    expect(c.signature, signature);
    c.dispose();
  });

  test(
    'placing the signature adds its strokes as pen marks in one step',
    () async {
      final c = make(saved: signature);
      await c.load();
      await pumpEventQueue();
      c
        ..setColor(PhotoMarkupMark.palette[2])
        ..setTool(PhotoMarkupTool.signature)
        ..placeSignature(const ui.Rect.fromLTWH(0.25, 0.25, 0.5, 0.5));
      expect(c.marks, hasLength(2));
      expect(c.marks.every((m) => m.tool == PhotoMarkupTool.pen), isTrue);
      expect(c.marks.first.points, const [
        ui.Offset(0.25, 0.5),
        ui.Offset(0.75, 0.5),
      ]);
      expect(c.marks.first.color, PhotoMarkupMark.palette[2]);
      // One undo takes the whole signature back off.
      c.undo();
      expect(c.marks, isEmpty);
      // Placed marks are saved as ordinary pen marks.
      c.redo();
      await c.save(asCopy: true);
      expect(saves.single.$1.map((m) => m['tool']), ['pen', 'pen']);
      c.dispose();
    },
  );

  test('with no saved signature, placing adds nothing', () async {
    final c = make();
    await c.load();
    await pumpEventQueue();
    expect(c.signature, isNull);
    c.placeSignature(const ui.Rect.fromLTWH(0.25, 0.25, 0.5, 0.5));
    expect(c.marks, isEmpty);
    c.dispose();
  });

  test('saving a signature keeps it and picks the tool to place it', () async {
    final c = make();
    await c.load();
    expect(await c.saveSignature(signature), isTrue);
    expect(signaturesSaved, [signature]);
    expect(c.signature, signature);
    expect(c.tool, PhotoMarkupTool.signature);
    expect(c.isSavingSignature, isFalse);
    c.dispose();
  });

  test('a failed signature save keeps the old one and the error', () async {
    final c = make(saved: signature, signatureError: ApiException(500, 'boom'));
    await c.load();
    await pumpEventQueue();
    expect(
      await c.saveSignature(const PhotoMarkupSignature(strokes: [])),
      isFalse,
    );
    expect(c.signature, signature);
    expect(c.signatureError, isA<ApiException>());
    c.clearSignatureError();
    expect(c.signatureError, isNull);
    c.dispose();
  });

  group('a photo marked up before (#4644)', () {
    final savedLine = PhotoMarkupMark(
      tool: PhotoMarkupTool.pen,
      points: line,
      color: PhotoMarkupMark.palette.first,
    );

    setUp(() => kept = [savedLine.toJson()]);

    test('opens with its marks over the original, unchanged', () async {
      final c = make();
      await c.load();
      expect(c.marks, [savedLine]);
      expect(c.savedMarks, [savedLine]);
      expect(baseLoads, 1);
      expect(loads, 0, reason: 'the preview shows the marks burned in');
      expect(c.hasChanges, isFalse);
      expect(c.canUndo, isFalse);
      c.dispose();
    });

    test('erasing a kept mark is a change, and undo takes it back', () async {
      final c = make();
      await c.load();
      c.erase(0);
      expect(c.marks, isEmpty);
      expect(c.hasChanges, isTrue);
      expect(c.canSaveCopy, isFalse);
      c.undo();
      expect(c.hasChanges, isFalse);
      c.dispose();
    });

    test('sends every mark, kept and new, on save', () async {
      final c = make();
      await c.load();
      c.addMark(box);
      await c.save(asCopy: false);
      expect(saves.single.$1, [savedLine.toJson(), c.marks.last.toJson()]);
      c.dispose();
    });

    test('a mark it cannot read is a load error', () async {
      kept = [
        {'tool': 'spray'},
      ];
      final c = make();
      await c.load();
      expect(c.preview, isNull);
      expect(c.loadError, isA<FormatException>());
      c.dispose();
    });
  });

  group('text boxes (#4641)', () {
    test('a box takes the color and text size, and each change is a step', () {
      final c = make()
        ..setTool(PhotoMarkupTool.text)
        ..setColor(PhotoMarkupMark.palette[3])
        ..setTextSize(0.08)
        ..addText(const ui.Offset(0.2, 0.3), 'Front door 🙂');
      final [mark] = c.marks;
      expect(mark.isText, isTrue);
      expect(mark.text, 'Front door ');
      expect(mark.color, PhotoMarkupMark.palette[3]);
      expect(mark.size, 0.08);
      expect(mark.points, const [ui.Offset(0.2, 0.3)]);

      c.moveText(0, const ui.Offset(0.5, 0.6));
      expect(c.marks.single.points, const [ui.Offset(0.5, 0.6)]);
      c.editText(0, 'Back gate');
      expect(c.marks.single.text, 'Back gate');
      expect(c.marks.single.points, const [ui.Offset(0.5, 0.6)]);

      c.undo();
      expect(c.marks.single.text, 'Front door ');
      c.undo();
      expect(c.marks.single.points, const [ui.Offset(0.2, 0.3)]);
      c.dispose();
    });

    test('text that says nothing adds nothing, and empties a box away', () {
      final c = make()..setTool(PhotoMarkupTool.text);
      c.addText(const ui.Offset(0.1, 0.1), ' \n ');
      expect(c.marks, isEmpty);
      c.addText(const ui.Offset(0.1, 0.1), 'Door');
      c.editText(0, '');
      expect(c.marks, isEmpty);
      expect(c.canUndo, isTrue);
      c.dispose();
    });

    test('the text tool draws no lines', () {
      final c = make()
        ..setTool(PhotoMarkupTool.text)
        ..addMark(line);
      expect(c.marks, isEmpty);
      c.dispose();
    });

    test('an edit holds at most maxTextRunesPerEdit characters', () {
      final c = make()..setTool(PhotoMarkupTool.text);
      const per = PhotoMarkupMark.maxTextRunes;
      for (var i = 0; i < PhotoMarkupMark.maxTextRunesPerEdit ~/ per; i++) {
        c.addText(const ui.Offset(0.1, 0.1), 'a' * per);
      }
      final full = c.marks.length;
      c.addText(const ui.Offset(0.1, 0.1), 'one more');
      expect(c.marks, hasLength(full));
      c.dispose();
    });

    test('saves text as the Quark reads it', () async {
      final c = make()
        ..setTool(PhotoMarkupTool.text)
        ..addText(const ui.Offset(0.25, 0.5), 'Front door\nBack gate');
      await c.save(asCopy: false);
      final [json] = saves.single.$1;
      expect(json['tool'], 'text');
      expect(json['text'], 'Front door\nBack gate');
      expect(json['size'], PhotoMarkupMark.defaultTextSize);
      expect(json.containsKey('width'), isFalse);
      c.dispose();
    });
  });
}
