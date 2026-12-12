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
  var loads = 0;

  PhotoMarkupController make({String relPath = 'Trip/beach.jpg'}) =>
      PhotoMarkupController(
        relPath: relPath,
        loadPreview: (path, {serial}) async {
          loads++;
          return Uint8List(1);
        },
        decode: (_) async => _image(),
        saveMarkup: (path, marks, {serial, asCopy = false}) async {
          saves.add((marks, asCopy));
          return asCopy ? 'Trip/beach (edited).jpg' : path;
        },
      );

  const line = [ui.Offset(0.1, 0.1), ui.Offset(0.4, 0.4)];
  const box = [ui.Offset(0.5, 0.5), ui.Offset(0.9, 0.9)];

  setUp(() {
    saves = [];
    loads = 0;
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
}
