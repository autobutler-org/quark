import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:quark/models/paginated_photos_response.dart';
import 'package:quark/models/photo_filter.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/files_service.dart';

import '../support/fake_quark_http.dart';

/// #3428: the Photos library lists videos beside photos, so the client asks
/// the photos list for them; the Quark keeps them out unless asked.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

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

      final converted = await FilesService.fetchPhotoBytes('photos/normal.jxl');
      expect(converted, [0xFF, 0xD8, 0xFF]);
      expect(requests.single.url.queryParameters['format'], 'jpeg');

      requests.clear();
      answerWith((request) {
        if (request.url.queryParameters['format'] == 'jpeg') {
          return http.Response('{"error":"image is too large to decode"}', 422);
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
}
