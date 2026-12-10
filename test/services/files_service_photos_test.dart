import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_filter.dart';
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

    expect(requests.single.url.path, '/api/v0/photos');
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
    expect(months.path, '/api/v0/photos/timeline');
    expect(months.queryParametersAll['tag'], ['3', '1']);
    expect(months.queryParameters['favorite'], 'true');
  });

  test('an empty filter adds nothing to the listing', () async {
    answer(200, {'photos': <Object>[], 'total': 0});

    await FilesService.getPhotos();

    final params = requests.single.url.queryParameters;
    expect(params.keys, isNot(contains('favorite')));
    expect(params.keys, isNot(contains('tag')));
    expect(params.keys, isNot(contains('q')));
  });
}
