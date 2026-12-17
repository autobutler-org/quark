import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_geometry_controller.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark_widgets/quark_widgets.dart';

ui.Image _image() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder);
  return recorder.endRecording().toImageSync(8, 6);
}

void main() {
  PhotoMetadata emptyMetadata({PhotoLensProfile? lensProfile}) => PhotoMetadata(
    fileName: 'house.jpg',
    fileSize: 100,
    mtime: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    width: 600,
    height: 400,
    albums: const [],
    lensProfile: lensProfile,
  );

  const sampleProfile = PhotoLensProfile(
    name: 'Canon EF 16-35mm f/2.8L USM',
    distortion: PhotoLensDistortion(
      model: PhotoLensDistortionModel.ptlens,
      a: 0.016,
      b: -0.032,
      c: -0.028,
      scale: 1.8027756377319946,
    ),
    vignetting: PhotoLensVignetting(k1: -0.88, k2: 0.51, k3: -0.37, scale: 1),
  );

  PhotoGeometryController controller({
    String relPath = 'Trip/house.jpg',
    PhotoLensProfile? initialLensProfile,
    PhotoLensProfile? metadataLensProfile,
    Object? metadataError,
    List<Map<String, Object?>>? previews,
    Object? previewError,
    List<Map<String, Object?>>? saves,
  }) => PhotoGeometryController(
    relPath: relPath,
    serial: 'USB1',
    initialLensProfile: initialLensProfile,
    loadMetadata: (path, {serial}) async {
      if (metadataError != null) throw metadataError;
      return emptyMetadata(lensProfile: metadataLensProfile);
    },
    loadPreview: (path, geometry, {serial, maxSide = 0}) async {
      previews?.add(geometry);
      if (previewError != null) throw previewError;
      return Uint8List(1);
    },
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
    debounce: Duration.zero,
  );

  test('loads the first preview, or the reason it could not', () async {
    final previews = <Map<String, Object?>>[];
    final ok = controller(previews: previews);
    await ok.load();
    expect(ok.image, isNotNull);
    expect(ok.previewError, isNull);
    expect(previews.single, const PhotoGeometry().toJson());
    ok.dispose();

    final failed = controller(previewError: Exception('404'));
    await failed.load();
    expect(failed.image, isNull);
    expect(failed.previewError, isNotNull);
    failed.dispose();
  });

  test('asks the Quark for the edit once it rests', () async {
    final previews = <Map<String, Object?>>[];
    final c = controller(previews: previews);
    await c.load();
    c.setGeometry(const PhotoGeometry(vertical: 0.2));
    c.setGeometry(const PhotoGeometry(vertical: 0.4));
    await pumpEventQueue();
    expect(previews, [
      const PhotoGeometry().toJson(),
      const PhotoGeometry(vertical: 0.4).toJson(),
    ]);
    expect(c.isPreviewing, isFalse);
    c.dispose();
  });

  test('previews only the lens corrections while placing corners', () async {
    final previews = <Map<String, Object?>>[];
    final c = controller(previews: previews);
    await c.load();
    c.setGeometry(const PhotoGeometry(vertical: 0.5, distortion: 0.3));
    await pumpEventQueue();
    c.setTool(PhotoGeometryTool.corners);
    expect(c.isPlacingCorners, isFalse);
    await pumpEventQueue();
    expect(previews.last, const PhotoGeometry(distortion: 0.3).toJson());
    expect(c.isPlacingCorners, isTrue);

    // Moving a corner does not change the photo they are placed on.
    final count = previews.length;
    c.setCorners(const [
      Offset(0.1, 0),
      Offset(1, 0),
      Offset(1, 1),
      Offset(0, 1),
    ]);
    await pumpEventQueue();
    expect(previews.length, count);
    expect(c.isPlacingCorners, isTrue);

    c.setTool(PhotoGeometryTool.perspective);
    await pumpEventQueue();
    expect(previews.last, c.geometry.toJson());
    expect(c.isPlacingCorners, isFalse);
    c.dispose();
  });

  test('setCorners clears stale keystone slider values', () {
    final c = controller();
    c.setGeometry(
      const PhotoGeometry(
        vertical: 0.5,
        horizontal: -0.4,
        distortion: 0.2,
        cropToClean: true,
      ),
    );
    const corners = [Offset(0.1, 0), Offset(1, 0), Offset(1, 1), Offset(0, 1)];
    c.setCorners(corners);
    expect(c.geometry.vertical, 0);
    expect(c.geometry.horizontal, 0);
    expect(c.geometry.corners, corners);
    expect(c.geometry.distortion, 0.2);
    expect(c.geometry.cropToClean, isTrue);
    c.dispose();
  });

  test(
    'clears previewError when reverting to an already-rendered preview',
    () async {
      final previews = <Map<String, Object?>>[];
      var shouldFail = false;
      final c = PhotoGeometryController(
        relPath: 'Trip/house.jpg',
        serial: 'USB1',
        loadMetadata: (path, {serial}) async => emptyMetadata(),
        loadPreview: (path, geometry, {serial, maxSide = 0}) async {
          previews.add(geometry);
          if (shouldFail) throw Exception('network');
          return Uint8List(1);
        },
        decode: (_) async => _image(),
        saveGeometry: (path, geometry, {serial, asCopy = false}) async => path,
        debounce: Duration.zero,
      );
      await c.load();
      expect(c.image, isNotNull);
      expect(c.previewError, isNull);

      shouldFail = true;
      c.setGeometry(const PhotoGeometry(vertical: 0.4));
      await pumpEventQueue();
      expect(c.previewError, isNotNull);
      final countAfterError = previews.length;

      var notifications = 0;
      c.addListener(() => notifications++);
      c.setGeometry(const PhotoGeometry());
      await pumpEventQueue();
      expect(c.previewError, isNull);
      expect(previews.length, countAfterError);
      expect(notifications, greaterThanOrEqualTo(2));
      c.dispose();
    },
  );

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

  test(
    'starts automatic lens correction on when metadata matches a profile',
    () async {
      final previews = <Map<String, Object?>>[];
      final saves = <Map<String, Object?>>[];
      final c = controller(
        metadataLensProfile: sampleProfile,
        previews: previews,
        saves: saves,
      );
      await c.load();

      expect(c.matchedLensProfile, sampleProfile);
      expect(c.geometry.lensProfile, sampleProfile);
      expect(c.hasChanges, isTrue);
      expect(
        previews.single,
        const PhotoGeometry(lensProfile: sampleProfile).toJson(),
      );

      // Switching to corners keeps the automatic lens profile in lensOnly.
      c.setGeometry(
        const PhotoGeometry(vertical: 0.3, lensProfile: sampleProfile),
      );
      await pumpEventQueue();
      c.setTool(PhotoGeometryTool.corners);
      await pumpEventQueue();
      expect(
        previews.last,
        const PhotoGeometry(lensProfile: sampleProfile).toJson(),
      );

      await c.save(asCopy: false);
      expect(
        (saves.single['geometry'] as Map<String, Object?>)['lensProfile'],
        sampleProfile.toJson(),
      );

      // Turning auto lens correction off clears lensProfile.
      c.setGeometry(const PhotoGeometry());
      expect(c.geometry.lensProfile, isNull);
      expect(c.hasChanges, isFalse);
      c.dispose();
    },
  );

  test(
    'uses initialLensProfile without fetching metadata and tolerates metadata failure',
    () async {
      var metadataCalls = 0;
      final c = PhotoGeometryController(
        relPath: 'Trip/house.jpg',
        initialLensProfile: sampleProfile,
        loadMetadata: (path, {serial}) async {
          metadataCalls++;
          return emptyMetadata();
        },
        loadPreview: (path, geometry, {serial, maxSide = 0}) async =>
            Uint8List(1),
        decode: (_) async => _image(),
        saveGeometry: (path, geometry, {serial, asCopy = false}) async => path,
        debounce: Duration.zero,
      );
      await c.load();
      expect(metadataCalls, 0);
      expect(c.matchedLensProfile, sampleProfile);
      expect(c.geometry.lensProfile, sampleProfile);
      c.dispose();

      final fallback = controller(metadataError: Exception('offline'));
      await fallback.load();
      expect(fallback.matchedLensProfile, isNull);
      expect(fallback.image, isNotNull);
      expect(fallback.previewError, isNull);
      fallback.dispose();
    },
  );
}
