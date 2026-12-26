// cspell:words MVIMG

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/utils/error_text.dart';

/// #3502: a motion photo's embedded video reaches the viewer through the
/// photo's metadata, and a photo without one reads as before.
void main() {
  Map<String, dynamic> body([Map<String, dynamic> extra = const {}]) => {
    'fileName': 'MVIMG_1.jpg',
    'fileSize': 10,
    'mtime': 1,
    'width': 4,
    'height': 3,
    'albums': <dynamic>[],
    ...extra,
  };

  // #4334: the Quark names the place a photo was taken, offline.
  test('reads the place the Quark named for a position', () {
    final exif = PhotoMetadata.fromJson(
      body({
        'exif': {
          'latitude': 48.8566,
          'longitude': 2.3522,
          'place': 'Paris, France',
        },
      }),
    ).exif!;

    expect(exif.place, 'Paris, France');
    expect(exif.hasLocation, isTrue);
  });

  test('a position with no place near it has none', () {
    final exif = PhotoMetadata.fromJson(
      body({
        'exif': {'latitude': 0.5, 'longitude': -140},
      }),
    ).exif!;

    expect(exif.place, isNull);
  });

  test('a plain still has no moving part', () {
    final meta = PhotoMetadata.fromJson(body());

    expect(meta.motionVideo, isNull);
    expect(meta.isLivePhoto, isFalse);
    expect(meta.canExportClip, isFalse);
  });

  test('a sidecar Live Photo reads as it always has', () {
    final meta = PhotoMetadata.fromJson(
      body({'livePhotoVideoPath': 'IMG_1.MOV'}),
    );

    expect(meta.isLivePhoto, isTrue);
    expect(meta.canExportClip, isTrue);
    expect(meta.motionVideo, isNull);
  });

  // #4159: the key photo the account sees, its own or the shared one.
  test('reads the key photo, and a photo without one has none', () {
    final key = PhotoMetadata.fromJson(
      body({
        'livePhotoVideoPath': 'IMG_1.MOV',
        'keyFrame': {
          'offsetMs': 1533,
          'shared': true,
          'mine': false,
          'version': 'a1b2',
          'needsImage': true,
        },
      }),
    ).keyFrame!;

    expect(key.offset, const Duration(milliseconds: 1533));
    expect(key.shared, isTrue);
    expect(key.mine, isFalse);
    expect(key.version, 'a1b2');
    expect(key.needsImage, isTrue);
    expect(PhotoMetadata.fromJson(body()).keyFrame, isNull);
  });

  test('an embedded video is read and playable', () {
    final meta = PhotoMetadata.fromJson(
      body({
        'motionVideo': {'size': 900, 'durationMs': 1500, 'videoCodec': 'h264'},
      }),
    );

    expect(meta.isLivePhoto, isTrue);
    expect(meta.canExportClip, isTrue);
    expect(meta.motionVideo!.playable, isTrue);
    expect(meta.motionVideo!.size, 900);
    expect(meta.motionVideo!.duration, const Duration(milliseconds: 1500));
    expect(meta.motionVideo!.videoCodec, 'h264');
  });

  test('a video the Quark could not read carries its reason', () {
    final meta = PhotoMetadata.fromJson(
      body({
        'motionVideo': {'size': 0, 'reason': 'missing'},
      }),
    );

    expect(meta.isLivePhoto, isTrue);
    expect(meta.canExportClip, isFalse);
    expect(meta.motionVideo!.playable, isFalse);
    expect(meta.motionVideo!.reason, 'missing');
  });

  test('every reason has its own sentence, and none shows a code', () {
    final sentences = {
      for (final reason in ['missing', 'damaged', 'unsupported_format', null])
        Errors.motionVideoUnavailable(reason),
    };

    expect(sentences, hasLength(4));
    for (final sentence in sentences) {
      expect(sentence, isNot(contains('_')));
      expect(sentence, contains('photo'));
    }
    // A reason this build does not know still gets a true sentence.
    expect(
      Errors.motionVideoUnavailable('something_new'),
      Errors.motionVideoUnavailable('unsupported_format'),
    );
  });

  test('the playback URL names the photo, not a second file', () {
    final url = FilesService.constructMotionVideoUrl(
      'trip/MVIMG 1.jpg',
      serial: 'USB1',
    );

    expect(url.path, '$apiBasePath/photos/motion-video');
    expect(url.queryParameters['relPath'], 'trip/MVIMG 1.jpg');
    expect(url.queryParameters['serial'], 'USB1');
  });

  test('reads hdr, and a photo the Quark does not mark is not HDR', () {
    Map<String, dynamic> json({bool? hdr}) => {
      'fileName': 'sunset.jpg',
      'fileSize': 1,
      'mtime': 1700000000,
      'width': 1,
      'height': 1,
      'albums': <Object>[],
      'hdr': ?hdr,
    };

    expect(PhotoMetadata.fromJson(json(hdr: true)).hdr, isTrue);
    expect(PhotoMetadata.fromJson(json()).hdr, isFalse);
  });

  // #4192: a panorama or a 360 photo says so; a flat photo, or a kind this
  // app does not know, opens flat.
  test('reads a 360 photo with the band of the sphere it covers', () {
    final projection = PhotoMetadata.fromJson(
      body({
        'projection': {
          'kind': 'sphere',
          'coverTop': 0.125,
          'coverBottom': 0.875,
        },
      }),
    ).projection;

    expect(projection?.isSphere, isTrue);
    expect(projection?.coverTop, 0.125);
    expect(projection?.coverBottom, 0.875);
  });

  test('reads a panorama', () {
    final projection = PhotoMetadata.fromJson(
      body({
        'projection': {'kind': 'panorama', 'coverTop': 0, 'coverBottom': 1},
      }),
    ).projection;

    expect(projection?.isSphere, isFalse);
  });

  test('a flat photo, or an unknown kind, has no projection', () {
    expect(PhotoMetadata.fromJson(body()).projection, isNull);
    expect(
      PhotoMetadata.fromJson(
        body({
          'projection': {'kind': 'fisheye'},
        }),
      ).projection,
      isNull,
    );
  });

  // #4176: the typed caption overrides the file's, and a Quark that sends
  // none leaves the photo without a caption and not editable.
  test('reads the caption, the file\'s caption and who may edit it', () {
    final meta = PhotoMetadata.fromJson(
      body({
        'caption': 'Typed',
        'embeddedCaption': 'From the file',
        'canEditCaption': true,
      }),
    );
    expect(meta.caption, 'Typed');
    expect(meta.shownCaption, 'Typed');
    expect(meta.canEditCaption, isTrue);
    expect(meta.withCaption('').shownCaption, 'From the file');

    final bare = PhotoMetadata.fromJson(body());
    expect(bare.shownCaption, '');
    expect(bare.canEditCaption, isFalse);
  });

  // Saving a caption must not reset the rest of the panel, such as a
  // location set by hand (#4175).
  test('withCaption keeps everything but the caption', () {
    final meta = PhotoMetadata.fromJson(
      body({
        'locationOverridden': true,
        'canEditLocation': true,
        'embeddedCaption': 'From the file',
        'canEditCaption': true,
      }),
    ).withCaption('Typed');
    expect(meta.caption, 'Typed');
    expect(meta.embeddedCaption, 'From the file');
    expect(meta.canEditCaption, isTrue);
    expect(meta.locationOverridden, isTrue);
    expect(meta.canEditLocation, isTrue);
  });
}
