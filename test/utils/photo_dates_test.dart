import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_metadata.dart';
import 'package:quark/utils/photo_dates.dart';

/// #4174: a capture date is shown, and written back, on the clock where the
/// photo was taken.
void main() {
  test('the wall clock is the moment in the photo\'s own zone', () {
    final at = DateTime.utc(2024, 5, 14, 12, 2);
    final wall = PhotoDates.wallClock(at, 120);
    expect(
      [wall.year, wall.month, wall.day, wall.hour, wall.minute],
      [2024, 5, 14, 14, 2],
    );
    final west = PhotoDates.wallClock(at, -300);
    expect(west.hour, 7);
  });

  test('offsets read the way a camera writes them', () {
    expect(PhotoDates.offsetLabel(0), 'UTC');
    expect(PhotoDates.offsetLabel(60), 'UTC+1');
    expect(PhotoDates.offsetLabel(-210), 'UTC-3:30');
    expect(PhotoDates.offsetLabel(345), 'UTC+5:45');
  });

  test('a date is written as RFC 3339 in its zone', () {
    expect(
      PhotoDates.rfc3339(DateTime(1994, 7, 1, 12), 120),
      '1994-07-01T12:00:00+02:00',
    );
    expect(
      PhotoDates.rfc3339(DateTime(2024, 1, 2, 3, 4, 5), -570),
      '2024-01-02T03:04:05-09:30',
    );
  });

  test('every offset offered is one the Quark accepts', () {
    expect(PhotoDates.offsets.first, -720);
    expect(PhotoDates.offsets.last, 840);
    expect(
      PhotoDates.offsets.contains(PhotoDates.deviceOffset(DateTime.now())),
      isTrue,
    );
  });

  test('metadata reads the date in use and the camera\'s', () {
    final meta = PhotoMetadata.fromJson({
      'fileName': 'a.jpg',
      'fileSize': 1,
      'mtime': 0,
      'width': 1,
      'height': 1,
      'albums': <dynamic>[],
      'canEditDate': true,
      'date': {
        'takenAt': '2024-05-14T07:02:00-05:00',
        'offsetMinutes': -300,
        'edited': true,
        'originalTakenAt': '2024-05-14T14:02:00+02:00',
        'originalOffsetMinutes': 120,
      },
    });
    expect(meta.canEditDate, isTrue);
    expect(meta.date?.edited, isTrue);
    expect(meta.date?.current.takenAt, DateTime.utc(2024, 5, 14, 12, 2));
    expect(meta.date?.current.offsetMinutes, -300);
    expect(meta.date?.original?.offsetMinutes, 120);
  });
}
