import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/paginated_photos_response.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/app_settings.dart';
import 'package:quark/services/files_service.dart';
import 'package:quark/services/thumbnail_cache_manager.dart';
import 'package:quark/services/upload_batch.dart';
import 'package:quark/utils/error_text.dart';

import '../support/app_settings.dart';
import '../support/fake_quark_http.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  // #5388: a save can name the copy it started from, and a refusal reaches the
  // caller as a 412.
  group('baseSha256', () {
    final base = 'ab' * 32;
    late http.Response reply;

    setUp(() {
      reply = http.Response('{"paths":["docs/a.qdoc"]}', 200);
      answerWith((_) => reply);
    });

    Future<List<String>> save({String? baseSha256}) => FilesService.uploadBytes(
      'docs',
      'a.qdoc',
      const [1],
      overwrite: true,
      baseSha256: baseSha256,
    );

    test('a save sends the hash of the copy it started from', () async {
      expect(await save(baseSha256: base), ['docs/a.qdoc']);

      expect(requests.single.url.path, '$apiBasePath/files/upload/docs');
      expect(requests.single.url.queryParameters, {
        'overwrite': 'true',
        'baseSha256': base,
      });
    });

    test('a save without one sends no parameter for it', () async {
      await save();

      expect(requests.single.url.queryParameters, {'overwrite': 'true'});
    });

    test('a refused save throws an ApiException with status 412', () async {
      reply = http.Response('{"error":"changed","landed":[]}', 412);

      await expectLater(
        save(baseSha256: base),
        throwsA(
          isA<ApiException>()
              .having((e) => e.statusCode, 'statusCode', 412)
              .having(
                (e) => e is UploadBatchFailure ? e.landed : null,
                'landed',
                isEmpty,
              ),
        ),
      );
      expect(requests, hasLength(1), reason: 'a 412 is not retried');
    });
  });

  // #4159: a Live Photo's key photo is saved as the frame's time and the
  // frame this device rendered, and reset to the camera's still.
  group('key frame', () {
    final frame = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);

    test('Make key photo sends the time and the frame', () async {
      answer(200, {
        'offsetMs': 1533,
        'shared': true,
        'mine': true,
        'version': 'ab12',
        'needsImage': false,
      });

      final saved = await FilesService.savePhotoKeyFrame(
        'Trip/IMG_1.HEIC',
        serial: 'USB1',
        offset: const Duration(milliseconds: 1533),
        frame: frame,
      );

      expect(saved.offset, const Duration(milliseconds: 1533));
      expect(saved.shared, isTrue);
      expect(saved.version, 'ab12');
      final request = requests.single;
      expect(request.method, 'PUT');
      expect(request.url.path, '$apiBasePath/photos/key-frame');
      expect(request.url.queryParameters, {
        'relPath': 'Trip/IMG_1.HEIC',
        'serial': 'USB1',
        'offsetMs': '1533',
      });
      expect(
        request.headers['content-type'],
        startsWith('multipart/form-data'),
      );
      expect(latin1.decode(request.bodyBytes), contains('name="frame"'));
    });

    test(
      'a refused key photo is an ApiException carrying the status',
      () async {
        answer(400, {'error': 'not a frame'});

        await expectLater(
          FilesService.savePhotoKeyFrame(
            'Trip/IMG_1.HEIC',
            offset: Duration.zero,
            frame: frame,
          ),
          throwsA(
            isA<ApiException>().having((e) => e.statusCode, 'status', 400),
          ),
        );
      },
    );

    test('Reset to original deletes the choice', () async {
      answer(204, null);

      await FilesService.resetPhotoKeyFrame('Trip/IMG_1.HEIC');

      final request = requests.single;
      expect(request.method, 'DELETE');
      expect(request.url.path, '$apiBasePath/photos/key-frame');
      expect(request.url.queryParameters, {'relPath': 'Trip/IMG_1.HEIC'});
    });
  });

  // #4163: an edit is finished with Save, over the photo, or Save as copy.
  group('photo edit', () {
    final edit = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3]);

    test('Save sends the edit to replace the photo', () async {
      answer(200, {'relPath': 'Trip/beach.jpg'});

      final saved = await FilesService.savePhotoEdit(
        'Trip/beach.jpg',
        edit,
        serial: 'USB1',
      );

      expect(saved, 'Trip/beach.jpg');
      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url.path, '$apiBasePath/photos/edit');
      expect(request.url.queryParameters, {
        'relPath': 'Trip/beach.jpg',
        'serial': 'USB1',
        'mode': 'replace',
      });
      expect(request.bodyBytes, edit);
    });

    test('Save as copy names the folder picked and returns the copy', () async {
      answer(200, {'relPath': 'Edits/beach (edited).jpg'});

      final saved = await FilesService.savePhotoEdit(
        'Trip/beach.jpg',
        edit,
        asCopy: true,
        destDir: 'Edits',
      );

      expect(saved, 'Edits/beach (edited).jpg');
      expect(requests.single.url.queryParameters, {
        'relPath': 'Trip/beach.jpg',
        'serial': '',
        'mode': 'copy',
        'destDir': 'Edits',
      });
    });

    test('a refused save is an ApiException carrying the status', () async {
      answer(422, {'error': "not in the photo's own format"});

      await expectLater(
        FilesService.savePhotoEdit('Trip/phone.heic', edit),
        throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 422)),
      );
    });

    test('Revert names the photo', () async {
      answer(200, <String, Object>{});

      await FilesService.revertPhotoEdit('Trip/beach.jpg', serial: 'USB1');

      final request = requests.single;
      expect(request.url.path, '$apiBasePath/photos/edit/revert');
      expect(jsonDecode(request.body), {
        'relPath': 'Trip/beach.jpg',
        'serial': 'USB1',
      });
    });

    test('metadata says whether an edit was saved over the photo', () {
      Map<String, dynamic> json([String? originalPath]) => {
        'fileName': 'beach.jpg',
        'fileSize': 10,
        'mtime': 1,
        'width': 4,
        'height': 3,
        'albums': <Object>[],
        'originalPath': ?originalPath,
      };

      expect(PhotoMetadata.fromJson(json()).isEdited, isFalse);
      final edited = PhotoMetadata.fromJson(
        json('Trip/.quark-originals/beach.jpg'),
      );
      expect(edited.isEdited, isTrue);
      expect(edited.originalPath, 'Trip/.quark-originals/beach.jpg');
    });
  });

  // #3428: the Photos library lists videos beside photos, so the client asks
  // the photos list for them; the Quark keeps them out unless asked.
  group('photos', () {
    test('asks the photos list for videos too', () async {
      answer(200, {'photos': <Object>[], 'total': 0});

      await FilesService.getPhotos();

      expect(requests.single.url.path, '$apiBasePath/photos');
      expect(requests.single.url.queryParameters['includeVideos'], 'true');
    });

    // #3567: the favorites and tag filters reach the listing and the month
    // count as query parameters, tags by id.
    test('passes the filter to the listing and the month count', () async {
      answer(200, {'photos': <Object>[], 'total': 0});
      const filter = PhotoFilter(favorites: true, tagIds: [3, 1], q: ' beach ');

      await FilesService.getPhotos(filter: filter);

      final listing = requests.single.url;
      expect(listing.queryParametersAll['tag'], ['3', '1']);
      expect(listing.queryParameters['favorite'], 'true');
      expect(listing.queryParameters['q'], 'beach');

      requests.clear();
      answer(200, {'months': <Object>[], 'total': 0});
      await FilesService.getPhotoTimeline(filter: filter);

      final months = requests.single.url;
      expect(months.path, '$apiBasePath/photos/timeline');
      expect(months.queryParametersAll['tag'], ['3', '1']);
      expect(months.queryParameters['favorite'], 'true');
    });

    test('lists and counts the shared library alone (#4181)', () async {
      answer(200, {
        'photos': [
          {'relPath': 'a.jpg', 'serial': '', 'inSharedLibrary': true},
          {'relPath': 'b.jpg', 'serial': ''},
        ],
        'total': 2,
      });
      const filter = PhotoFilter(shared: true);

      final page = await FilesService.getPhotos(filter: filter);

      expect(requests.single.url.queryParameters['under'], 'shared');
      expect(page.photos.map((p) => p.inSharedLibrary), [true, false]);
      // The cached listing a cold launch shows keeps the mark.
      expect(
        page.photos.map((p) => PhotoItem.fromJson(p.toJson()).inSharedLibrary),
        [true, false],
      );

      requests.clear();
      answer(200, {'months': <Object>[], 'total': 0});
      await FilesService.getPhotoTimeline(filter: filter);
      expect(requests.single.url.queryParameters['under'], 'shared');
    });

    test('an empty filter adds nothing to the listing', () async {
      answer(200, {'photos': <Object>[], 'total': 0});

      await FilesService.getPhotos();

      final params = requests.single.url.queryParameters;
      expect(params.keys, isNot(contains('favorite')));
      expect(params.keys, isNot(contains('tag')));
      expect(params.keys, isNot(contains('q')));
    });

    // #4653: JPEG XL asks the server for a JPEG first, and falls back to the
    // original file when the server refuses it with 422 (over the 24 MP cap).
    test(
      'JPEG XL requests format=jpeg and falls back to original on 422',
      () async {
        answerWith((request) {
          if (request.url.queryParameters['format'] == 'jpeg') {
            return http.Response.bytes([0xFF, 0xD8, 0xFF], 200);
          }
          return http.Response('unexpected', 500);
        });

        final converted = await FilesService.fetchPhotoBytes(
          'photos/normal.jxl',
        );
        expect(converted, [0xFF, 0xD8, 0xFF]);
        expect(requests.single.url.queryParameters['format'], 'jpeg');

        requests.clear();
        answerWith((request) {
          if (request.url.queryParameters['format'] == 'jpeg') {
            return http.Response(
              '{"error":"image is too large to decode"}',
              422,
            );
          }
          return http.Response.bytes([0xFF, 0x0A, 0x01], 200);
        });

        final fallback = await FilesService.fetchPhotoBytes('photos/huge.jxl');
        expect(fallback, [0xFF, 0x0A, 0x01]);
        expect(requests, hasLength(2));
        expect(requests[0].url.queryParameters['format'], 'jpeg');
        expect(requests[1].url.queryParameters.containsKey('format'), isFalse);
      },
    );
  });

  // The Quark's answer to a thumbnail request decides whether a client renders
  // one itself (#2381).
  group('thumbnail probe', () {
    test('a thumbnail is served', () async {
      answerRaw(200, 'jpeg');
      final probe = await FilesService.probeThumbnail('a.mp4');
      expect(probe.served, isTrue);
      expect(probe.clientRender, isFalse);
    });

    test('a clientRender 404 carries the file version', () async {
      answer(404, {
        'error': 'no thumbnail',
        'clientRender': true,
        'modTime': '2026-09-24T10:00:00Z',
      });
      final probe = await FilesService.probeThumbnail('a.mp4', serial: 'sd1');
      expect(probe.served, isFalse);
      expect(probe.clientRender, isTrue);
      expect(probe.modTime, '2026-09-24T10:00:00Z');
      expect(probe.reason, isEmpty);
    });

    test('a clientRender 404 carries why the Quark could not render', () async {
      answer(404, {
        'error': 'no thumbnail',
        'clientRender': true,
        'modTime': '2026-09-24T10:00:00Z',
        'reason': 'unreadable',
      });
      final probe = await FilesService.probeThumbnail('a.mp4');
      expect(probe.reason, 'unreadable');
    });

    test('a plain 404 is only missing', () async {
      answer(404, {'error': 'thumbnail not found'});
      final probe = await FilesService.probeThumbnail('a.mp4');
      expect(probe.served, isFalse);
      expect(probe.clientRender, isFalse);
    });

    test('any other failure is an error', () async {
      answerRaw(500);
      await expectLater(
        FilesService.probeThumbnail('a.mp4'),
        throwsA(isA<ApiException>()),
      );
    });
  });

  // #4217: a thumbnail URL names the photo's version in `v`, so the Quark can
  // serve it as immutable, and a new version is a new URL and a new store entry.
  group('thumbnail url', () {
    setUp(() async {
      await useTestAppSettings(
        hosts: [HostEntry(name: 'Home', hostAddress: 'https://quark.local')],
        username: 'ada',
        sessionToken: 'token-a',
        secureStorage: <String, String>{},
      );
    });

    Uri thumbnail({String? version}) => FilesService.constructThumbnailUrl(
      '/photos/beach.jpg',
      size: 'md',
      version: version,
    );

    test('a version goes in v beside the other parameters', () {
      final url = thumbnail(version: '1700000000.1');
      expect(url.path, '$apiBasePath/thumbnails/photos/beach.jpg');
      expect(url.queryParameters['v'], '1700000000.1');
      expect(url.queryParameters['size'], 'md');
    });

    test('without a version the URL is unversioned, as before', () {
      expect(thumbnail().queryParameters.containsKey('v'), isFalse);
    });

    test('a rotation is a new URL and a new store entry', () {
      final before = thumbnail(version: '1700000000.0');
      final after = thumbnail(version: '1700000000.1');
      expect(after, isNot(before));
      expect(
        ThumbnailCacheManager.keyFor(after),
        isNot(ThumbnailCacheManager.keyFor(before)),
      );
    });
  });

  group('trim', () {
    test('queues the trim and returns its job (#3426)', () async {
      answer(202, {'jobId': 42});

      final jobId = await FilesService.trimVideo(
        'videos/a.mp4',
        serial: 'USB 1',
        startMs: 1000,
        endMs: 5000,
      );

      expect(jobId, 42);
      expect(jsonDecode(requests.single.body), {
        'relPath': 'videos/a.mp4',
        'serial': 'USB 1',
        'startMs': 1000,
        'endMs': 5000,
      });
    });
  });
}
