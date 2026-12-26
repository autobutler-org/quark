import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/photo_date.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/photo_dates_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// #4174: every date change is one POST /photos/date.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  const photo = [(serial: 'USB1', relPath: 'Scans/a.jpg')];

  test('set sends the date with its zone', () async {
    answer(200, {
      'changed': 1,
      'skipped': <dynamic>[],
      'previous': <dynamic>[],
    });

    await PhotoDatesService.adjust(
      photo,
      PhotoDateAction.set(DateTime(1994, 7, 1, 12), 120),
    );

    final request = requests.single;
    expect(request.method, 'POST');
    expect(request.url.path, '$apiBasePath/photos/date');
    expect(jsonDecode(request.body), {
      'action': 'set',
      'photos': [
        {'serial': 'USB1', 'relPath': 'Scans/a.jpg'},
      ],
      'takenAt': '1994-07-01T12:00:00+02:00',
    });
  });

  test('a shift sends seconds and reads back what Undo needs', () async {
    answer(200, {
      'changed': 1,
      'skipped': [
        {'serial': '', 'relPath': 'b.jpg', 'reason': 'no_date'},
      ],
      'previous': [
        {'serial': 'USB1', 'relPath': 'Scans/a.jpg', 'edit': null},
      ],
    });

    final result = await PhotoDatesService.adjust(
      photo,
      const PhotoDateAction.shift(Duration(hours: -2)),
    );

    expect(jsonDecode(requests.single.body)['shiftSeconds'], -7200);
    expect(result.changed, 1);
    expect(result.skipped, 1);
    expect(result.previous.single.relPath, 'Scans/a.jpg');
    expect(result.previous.single.edit, isNull);
  });

  test('restore sends the previous list back', () async {
    answer(200, {
      'changed': 1,
      'skipped': <dynamic>[],
      'previous': <dynamic>[],
    });

    await PhotoDatesService.adjust(
      const [],
      PhotoDateAction.restore([
        PhotoDateEdit(
          serial: '',
          relPath: 'a.jpg',
          edit: PhotoDateValue(
            takenAt: DateTime.utc(2024, 5, 14, 12),
            offsetMinutes: 60,
          ),
        ),
      ]),
    );

    expect(jsonDecode(requests.single.body)['previous'], [
      {
        'serial': '',
        'relPath': 'a.jpg',
        'edit': {'takenAt': '2024-05-14T12:00:00.000Z', 'offsetMinutes': 60},
      },
    ]);
  });

  test('a read-only photo is an ApiException carrying 403', () async {
    answer(403, {'error': 'read only'});

    expect(
      () => PhotoDatesService.adjust(photo, const PhotoDateAction.revert()),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 403)),
    );
  });
}
