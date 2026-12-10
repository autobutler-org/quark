import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_retouch_controller.dart';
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

/// #4207, #4512, #4513, #4514: the retouch editor's regions, strokes, history
/// and save.
void main() {
  late List<List<PhotoRetouchRegion>> renders;
  late List<(List<Map<String, Object?>>, bool)> saves;
  late List<List<PhotoRetouchRegion>> searches;
  ui.Offset? found;

  PhotoRetouchController make({String relPath = 'Trip/sign.jpg'}) =>
      PhotoRetouchController(
        relPath: relPath,
        loadPreview: (path, {serial}) async => Uint8List(1),
        decode: (_) async => PhotoPixels(
          image: _image(),
          rgba: Uint8List(64),
          width: 4,
          height: 4,
        ),
        render: (photo, regions) async {
          renders.add(regions);
          return photo.rgba;
        },
        toImage: (rgba, w, h) async => _image(),
        findHealOffset: (photo, before, points, brush) async {
          searches.add(before);
          return found;
        },
        saveRetouch: (path, regions, {serial, asCopy = false}) async {
          saves.add((regions, asCopy));
          return asCopy ? 'Trip/sign (edited).jpg' : path;
        },
      );

  const box = [ui.Offset(0.1, 0.1), ui.Offset(0.4, 0.4)];
  const other = [ui.Offset(0.5, 0.5), ui.Offset(0.9, 0.9)];

  setUp(() {
    renders = [];
    saves = [];
    searches = [];
    found = const ui.Offset(0.25, -0.1);
  });

  test(
    'a heal finds its own source, as a step, and its source moves',
    () async {
      final c = make();
      await c.load();
      c.addRegion(box);
      c.setEffect(PhotoRetouchEffect.heal);
      expect(c.shape, PhotoRetouchShape.stroke);
      expect(c.isPickingSource, isFalse, reason: 'a heal picks no source');

      const spot = [ui.Offset(0.5, 0.5), ui.Offset(0.52, 0.5)];
      c
        ..setBrush(const PhotoRetouchBrush(size: 0.03, hardness: 0.7))
        ..addRegion(spot);
      await pumpEventQueue();
      expect(searches.single, hasLength(1), reason: 'searched on the box');
      final heal = c.regions.last;
      expect(heal.effect, PhotoRetouchEffect.heal);
      expect(heal.points, spot);
      expect(heal.brush, const PhotoRetouchBrush(size: 0.03, hardness: 0.7));
      expect(heal.offset, const ui.Offset(0.25, -0.1));

      c
        ..select(1)
        ..moveSelectedSource(const ui.Offset(-0.2, 0.1));
      expect(c.regions.last.offset, const ui.Offset(-0.2, 0.1));
      expect(c.selected, 1, reason: 'the moved stroke stays selected');
      c.undo();
      expect(c.regions.last.offset, const ui.Offset(0.25, -0.1));

      await c.save(asCopy: true);
      final sent = saves.single.$1.last;
      expect(sent['effect'], 'heal');
      expect(sent['offset'], {'x': 0.25, 'y': -0.1});

      found = null;
      c.addRegion(spot);
      await pumpEventQueue();
      expect(c.regions, hasLength(2), reason: 'no patch fits, nothing added');
    },
  );

  test(
    'undoing while a heal search is pending discards the stale heal and preserves redo',
    () async {
      final pending = Completer<ui.Offset?>();
      final c = PhotoRetouchController(
        relPath: 'Trip/sign.jpg',
        loadPreview: (path, {serial}) async => Uint8List(1),
        decode: (_) async => PhotoPixels(
          image: _image(),
          rgba: Uint8List(64),
          width: 4,
          height: 4,
        ),
        render: (photo, regions) async => photo.rgba,
        toImage: (rgba, w, h) async => _image(),
        findHealOffset: (photo, before, points, brush) => pending.future,
        saveRetouch: (path, regions, {serial, asCopy = false}) async => path,
      );
      await c.load();
      c
        ..addRegion(box)
        ..setEffect(PhotoRetouchEffect.heal)
        ..addRegion(const [ui.Offset(0.5, 0.5)]);
      expect(c.regions, hasLength(1));

      c.undo();
      expect(c.regions, isEmpty);
      expect(c.canRedo, isTrue);

      pending.complete(const ui.Offset(0.25, 0));
      await pumpEventQueue();
      expect(c.regions, isEmpty, reason: 'stale heal must be discarded');
      expect(c.canRedo, isTrue, reason: 'redo stack must stay intact');
      c.dispose();
    },
  );

  test('a clone stroke copies from the picked source, as a step', () async {
    final c = make();
    await c.load();
    c.setEffect(PhotoRetouchEffect.clone);
    expect(c.shape, PhotoRetouchShape.stroke);
    expect(c.isPickingSource, isTrue);

    const path = [ui.Offset(0.5, 0.5), ui.Offset(0.6, 0.55)];
    c.addRegion(path);
    expect(c.hasChanges, isFalse, reason: 'no source picked yet');

    c
      ..setSource(const ui.Offset(0.2, 0.25))
      ..setBrush(const PhotoRetouchBrush(size: 0.1, hardness: 1, opacity: 0.5))
      ..addRegion(path);
    expect(c.isPickingSource, isFalse);
    final stroke = c.regions.single;
    expect(stroke.effect, PhotoRetouchEffect.clone);
    expect(stroke.shape, PhotoRetouchShape.stroke);
    expect(
      stroke.brush,
      const PhotoRetouchBrush(size: 0.1, hardness: 1, opacity: 0.5),
    );
    expect(stroke.offset!.dx, closeTo(-0.3, 1e-9));
    expect(stroke.offset!.dy, closeTo(-0.25, 1e-9));

    c.pickSource();
    expect(c.isPickingSource, isTrue);
    c.setSource(const ui.Offset(0.9, 0.9));
    c.addRegion(const [ui.Offset(0.4, 0.4)]);
    expect(c.regions, hasLength(2));
    expect(c.regions.last.offset, const ui.Offset(0.5, 0.5));

    c.select(0);
    c.removeSelected();
    expect(c.regions.single.offset, const ui.Offset(0.5, 0.5));
    c.undo();
    expect(c.regions, hasLength(2));

    await c.save(asCopy: true);
    final sent = saves.single.$1.first;
    expect(sent['effect'], 'clone');
    expect(sent['shape'], 'stroke');
    expect(sent['brush'], {'size': 0.1, 'hardness': 1.0, 'opacity': 0.5});
    expect(sent['offset'], isA<Map<String, Object?>>());

    c.setEffect(PhotoRetouchEffect.blur);
    expect(c.isPickingSource, isFalse);
    expect(c.shape, PhotoRetouchShape.rectangle);
  });

  test('each region is a step that undo and redo walk', () async {
    final c = make();
    await c.load();
    expect(c.preview, isNotNull);
    expect(c.hasChanges, isFalse);

    c.addRegion(box);
    c
      ..setEffect(PhotoRetouchEffect.pixelate)
      ..setShape(PhotoRetouchShape.ellipse)
      ..setStrength(0.5)
      ..addRegion(other);
    expect(c.regions, hasLength(2));
    expect(c.regions.last.effect, PhotoRetouchEffect.pixelate);
    expect(c.regions.last.shape, PhotoRetouchShape.ellipse);
    expect(c.regions.last.strength, 0.5);
    expect(c.regions.first.effect, PhotoRetouchEffect.blur);

    c.undo();
    expect(c.regions, hasLength(1));
    expect(c.canRedo, isTrue);
    c.redo();
    expect(c.regions, hasLength(2));
    c
      ..undo()
      ..undo();
    expect(c.hasChanges, isFalse);
    expect(c.canUndo, isFalse);

    // A new step drops what was undone.
    c.redo();
    c.addRegion(other);
    expect(c.canRedo, isFalse);
    expect(c.regions, hasLength(2));
    await pumpEventQueue();
    expect(renders, isNotEmpty);
    c.dispose();
  });

  test('removing the selected region is a step of its own', () async {
    final c = make();
    await c.load();
    c
      ..addRegion(box)
      ..addRegion(other)
      ..select(0);
    expect(c.selected, 0);
    c.removeSelected();
    expect(c.selected, isNull);
    expect(c.regions.single.points, other);
    c.undo();
    expect(c.regions, hasLength(2));
    c.dispose();
  });

  test('red eye draws an ellipse, one undoable step per eye (#4512)', () async {
    final c = make();
    await c.load();
    c
      ..setShape(PhotoRetouchShape.freehand)
      ..setEffect(PhotoRetouchEffect.redEye);
    expect(c.shape, PhotoRetouchShape.ellipse);
    c
      ..addRegion(box)
      ..addRegion(other);
    expect(c.regions, hasLength(2));
    for (final r in c.regions) {
      expect(r.effect, PhotoRetouchEffect.redEye);
      expect(r.shape, PhotoRetouchShape.ellipse);
    }
    c.undo();
    expect(c.regions.single.points, box);
    c.setEffect(PhotoRetouchEffect.blur);
    expect(c.shape, PhotoRetouchShape.freehand);
    c.dispose();
  });

  test('saves the regions in order, over the photo or as a copy', () async {
    final c = make();
    await c.load();
    c
      ..addRegion(box)
      ..addRegion(other);
    expect(await c.save(asCopy: false), 'Trip/sign.jpg');
    expect(await c.save(asCopy: true), 'Trip/sign (edited).jpg');
    expect(saves.map((s) => s.$2), [false, true]);
    final sent = saves.first.$1;
    expect(sent, hasLength(2));
    expect(sent.first['effect'], 'blur');
    expect(sent.first['shape'], 'rectangle');
    expect(c.isSaving, isFalse);
    c.dispose();
  });

  test('saves over only the formats the Quark encodes', () {
    expect(make(relPath: 'a.JPG').canSaveOver, isTrue);
    expect(make(relPath: 'a.png').canSaveOver, isTrue);
    expect(make(relPath: 'a.webp').canSaveOver, isFalse);
    expect(make(relPath: 'a.heic').canSaveOver, isFalse);
  });

  test('keeps a load failure to show', () async {
    final c = PhotoRetouchController(
      relPath: 'a.jpg',
      loadPreview: (path, {serial}) async => null,
    );
    await c.load();
    expect(c.loadError, isNotNull);
    expect(c.preview, isNull);
    c.dispose();
  });

  test(
    'refuses camera RAW and HEIC photos up front without loading a preview',
    () async {
      for (final path in [
        'Trip/IMG_001.CR2',
        'Trip/IMG_001.dng',
        'Trip/IMG_001.NEF',
        'Trip/IMG_001.heic',
        'Trip/IMG_001.HEIF',
        'Trip/IMG_001.avif',
        'Trip/IMG_001.jxl',
      ]) {
        var previewCalled = false;
        final c = PhotoRetouchController(
          relPath: path,
          loadPreview: (_, {serial}) async {
            previewCalled = true;
            return Uint8List(1);
          },
        );
        await c.load();
        expect(
          previewCalled,
          isFalse,
          reason: '$path should be refused up front',
        );
        expect(
          Errors.photoEdit(c.loadError, 'load the photo'),
          Errors.photoEditUnsupportedFormat,
          reason: '$path should record unsupported-format error',
        );
        expect(c.preview, isNull, reason: '$path should have no preview');
        c.dispose();
      }
      for (final path in [
        'a.jpg',
        'a.JPEG',
        'a.png',
        'a.gif',
        'a.webp',
        'a.bmp',
        'a.tif',
        'a.TIFF',
      ]) {
        expect(
          make(relPath: path).canEdit,
          isTrue,
          reason: '$path is editable',
        );
      }
    },
  );
}
