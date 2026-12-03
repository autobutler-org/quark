import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_geometry_controller.dart';
import 'package:quark_widgets/quark_widgets.dart';

ui.Image _image() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder);
  return recorder.endRecording().toImageSync(8, 6);
}

void main() {
  PhotoGeometryController controller({
    String relPath = 'Trip/house.jpg',
    Future<Uint8List?> Function()? preview,
    List<Map<String, Object?>>? saves,
  }) => PhotoGeometryController(
    relPath: relPath,
    serial: 'USB1',
    loadPreview: (path, {serial}) async =>
        preview == null ? Uint8List(1) : preview(),
    decode: (_) async => _image(),
    saveGeometry: (path, geometry, {serial, asCopy = false}) async {
      saves?.add({
        'path': path,
        'serial': serial,
        'asCopy': asCopy,
        'geometry': geometry,
      });
      return asCopy ? 'Trip/house (edited).jpg' : path;
    },
  );

  test('loads the preview, or the reason it could not', () async {
    final ok = controller();
    await ok.load();
    expect(ok.image, isNotNull);
    expect(ok.loadError, isNull);
    ok.dispose();

    final failed = controller(preview: () async => throw Exception('404'));
    await failed.load();
    expect(failed.image, isNull);
    expect(failed.loadError, isNotNull);
    failed.dispose();
  });

  test('has changes once the edit changes the photo', () {
    final c = controller();
    expect(c.hasChanges, isFalse);
    c.setGeometry(const PhotoGeometry(cropToClean: true));
    expect(c.hasChanges, isFalse);
    c.setCorners(const [
      Offset(0.1, 0),
      Offset(1, 0),
      Offset(1, 1),
      Offset(0, 1),
    ]);
    expect(c.hasChanges, isTrue);
    expect(c.geometry.cropToClean, isTrue);
    c.setTool(PhotoGeometryTool.lens);
    expect(c.tool, PhotoGeometryTool.lens);
    c.dispose();
  });

  test('saves over only a JPEG or a PNG', () {
    for (final (path, over) in [
      ('a.jpg', true),
      ('a.JPEG', true),
      ('a.png', true),
      ('a.webp', false),
      ('a.heic', false),
      ('no extension', false),
    ]) {
      final c = controller(relPath: path);
      expect(c.canSaveOver, over, reason: path);
      c.dispose();
    }
  });

  test('sends the edit and how to finish it', () async {
    final saves = <Map<String, Object?>>[];
    final c = controller(saves: saves);
    c.setGeometry(const PhotoGeometry(vertical: 0.5, cropToClean: true));
    var sawSaving = false;
    c.addListener(() => sawSaving |= c.isSaving);

    expect(await c.save(asCopy: true), 'Trip/house (edited).jpg');
    expect(sawSaving, isTrue);
    expect(c.isSaving, isFalse);
    expect(saves.single, {
      'path': 'Trip/house.jpg',
      'serial': 'USB1',
      'asCopy': true,
      'geometry': const PhotoGeometry(
        vertical: 0.5,
        cropToClean: true,
      ).toJson(),
    });
    c.dispose();
  });
}
