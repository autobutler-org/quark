import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_location_controller.dart';
import 'package:quark/services/photo_location_service.dart';
import 'package:quark/utils/error_text.dart';

/// One call the fake Quark received.
typedef _Call = ({
  PhotoLocationChange change,
  int count,
  double? latitude,
  double? longitude,
});

void main() {
  List<({String serial, String relPath})> photos(int n) => [
    for (var i = 0; i < n; i++) (serial: '', relPath: 'p/$i.jpg'),
  ];

  test('sends the change and the position for every photo', () async {
    final calls = <_Call>[];
    final c = PhotoLocationController(
      photos: photos(2),
      changeLocation: (change, {required photos, latitude, longitude}) async {
        calls.add((
          change: change,
          count: photos.length,
          latitude: latitude,
          longitude: longitude,
        ));
      },
    );

    expect(
      await c.apply(PhotoLocationChange.set, latitude: 48.85, longitude: 2.35),
      isTrue,
    );
    expect(await c.apply(PhotoLocationChange.remove), isTrue);

    expect(calls, [
      (
        change: PhotoLocationChange.set,
        count: 2,
        latitude: 48.85,
        longitude: 2.35,
      ),
      (
        change: PhotoLocationChange.remove,
        count: 2,
        latitude: null,
        longitude: null,
      ),
    ]);
    expect(c.error, isNull);
    expect(c.isSubmitting, isFalse);
  });

  test('a selection past the limit goes in batches of the limit', () async {
    final sizes = <int>[];
    final c = PhotoLocationController(
      photos: photos(PhotoLocationService.maxPhotos + 5),
      changeLocation: (change, {required photos, latitude, longitude}) async {
        sizes.add(photos.length);
      },
    );

    expect(await c.apply(PhotoLocationChange.revert), isTrue);
    expect(sizes, [PhotoLocationService.maxPhotos, 5]);
  });

  test('a refusal is kept as the error and reported as not done', () async {
    var notified = 0;
    final c = PhotoLocationController(
      photos: photos(1),
      changeLocation: (change, {required photos, latitude, longitude}) async {
        throw const ApiException(403, 'read only');
      },
    )..addListener(() => notified++);

    expect(await c.apply(PhotoLocationChange.remove), isFalse);
    expect(c.error, isA<ApiException>());
    expect(c.isSubmitting, isFalse);
    expect(notified, 2, reason: 'once on the way out, once on the answer');
  });

  test('ignores a second change while one is out', () async {
    var calls = 0;
    final c = PhotoLocationController(
      photos: photos(1),
      changeLocation: (change, {required photos, latitude, longitude}) async {
        calls++;
        await Future<void>.delayed(Duration.zero);
      },
    );

    final first = c.apply(PhotoLocationChange.remove);
    expect(c.isSubmitting, isTrue);
    expect(await c.apply(PhotoLocationChange.remove), isFalse);
    expect(await first, isTrue);
    expect(calls, 1);
  });
}
