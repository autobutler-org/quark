import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/animation_editor_controller.dart';
import 'package:quark/controllers/collage_editor_controller.dart';
import 'package:quark/controllers/montage_previews.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark/utils/montage_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

List<MontagePhoto> photos(int n) => [
  for (var i = 0; i < n; i++)
    MontagePhoto(relPath: 'trip/p$i.jpg', name: 'p$i.jpg', serial: ''),
];

/// Previews that load at once: every photo 4:3, except a third one that has
/// none, as a HEIC does.
Future<MontagePreview> loadPreview(MontagePhoto photo) async {
  if (photo.relPath == 'trip/p2.jpg') throw Exception('no preview');
  return MontagePreview(bytes: Uint8List(0), aspect: 4 / 3);
}

void main() {
  group('CollageEditorController', () {
    test('starts on the layout with a tile for every photo', () {
      final c = CollageEditorController(photos: photos(4));
      expect(c.layout.tiles, hasLength(4));
      expect(c.layouts.map((l) => l.tiles.length), everyElement(lessThan(5)));
      c.dispose();
    });

    test('saves the tiles as the preview shows them', () async {
      Map<String, Object?>? sent;
      final c = CollageEditorController(
        photos: photos(4),
        loadPreview: loadPreview,
        createCollage:
            ({
              required tiles,
              required width,
              required height,
              required border,
              required borderColor,
            }) async {
              sent = {
                'tiles': tiles,
                'width': width,
                'height': height,
                'border': border,
                'borderColor': borderColor,
              };
              return const MontageResult(relPath: 'trip/p1 collage.jpg');
            },
      );
      await c.previews.load();
      c
        ..setLayout(CollageLayout.all.firstWhere((l) => l.id == 'four_grid'))
        ..swap(0, 1)
        ..setCrop(2, const CollageCrop(zoom: 2))
        ..setBorder(.01)
        ..setBorderColor(const Color(0xFF000000));

      final result = await c.save();
      expect(result.name, 'p1 collage.jpg');
      expect(sent!['width'], 4096);
      expect(sent!['height'], 4096);
      expect(sent!['border'], 41);
      expect(sent!['borderColor'], '#000000');
      final tiles = sent!['tiles']! as List<Map<String, Object?>>;
      // Tile 0 holds the second photo after the swap, centered.
      expect(tiles[0]['relPath'], 'trip/p1.jpg');
      expect(tiles[0]['rect'], {'x': 0.0, 'y': 0.0, 'w': 0.5, 'h': 0.5});
      final crop0 = tiles[0]['crop']! as Map<String, double>;
      expect(crop0['w']!, closeTo(.75, .01));
      // The zoomed tile's photo has no preview, so the Quark centers it.
      expect(tiles[2]['relPath'], 'trip/p2.jpg');
      expect(tiles[2]['crop'], isNull);
      expect(c.isSaving, isFalse);
      c.dispose();
    });
  });

  group('AnimationEditorController', () {
    test('saves the photos in the order and at the speed set', () async {
      List<MontagePhoto>? sent;
      Duration? delay;
      bool? bounced;
      final c = AnimationEditorController(
        photos: photos(10),
        loadPreview: loadPreview,
        createAnimation:
            ({required photos, required frameDelay, required bounce}) async {
              sent = photos;
              delay = frameDelay;
              bounced = bounce;
              return const MontageResult(relPath: 'trip/p1 animation.gif');
            },
      );
      await c.previews.load();
      c
        ..reorder(0, 9)
        ..setFrameDelay(const Duration(milliseconds: 250))
        ..setBounce(true);
      expect(c.frameAspect, 4 / 3);

      await c.save();
      expect(sent!.map((p) => p.name), [
        for (var i = 1; i < 10; i++) 'p$i.jpg',
        'p0.jpg',
      ]);
      expect(delay, const Duration(milliseconds: 250));
      expect(bounced, isTrue);
      c.dispose();
    });
  });

  test('a result names the photos the Quark left out', () {
    final result = MontageResult.fromJson({
      'relPath': 'trip/p0 collage.jpg',
      'serial': '',
      'skipped': [
        {'relPath': 'trip/IMG_1.heic', 'serial': ''},
      ],
    });
    expect(result.name, 'p0 collage.jpg');
    expect(result.skipped, ['IMG_1.heic']);
  });

  test(
    'MontagePreviews stops remaining fetches when disposed mid-load',
    () async {
      final started = <String>[];
      final completers = <Completer<MontagePreview>>[];
      final previews = MontagePreviews(
        photos(10),
        loadPreview: (photo) {
          started.add(photo.name);
          if (started.length <= MontageConfig.previewConcurrency) {
            final completer = Completer<MontagePreview>();
            completers.add(completer);
            return completer.future;
          }
          return Future.value(
            MontagePreview(bytes: Uint8List(0), aspect: 4 / 3),
          );
        },
      );

      final loading = previews.load();
      await Future<void>.delayed(Duration.zero);
      expect(started, hasLength(MontageConfig.previewConcurrency));

      previews.dispose();
      for (final completer in completers) {
        completer.complete(MontagePreview(bytes: Uint8List(0), aspect: 4 / 3));
      }
      await loading;

      expect(started, hasLength(MontageConfig.previewConcurrency));
      for (var i = 0; i < 10; i++) {
        expect(previews[i], isNull);
      }
    },
  );
}
