import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/reading_state_service.dart';
import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/utils/reading_device_name.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookLocator;

import '../support/fake_quark_http.dart';

/// The reading state API client (#4847, #4849): the routes it calls, the
/// deviceName it sends, and the timestamps it reads back.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('get asks for one book and reads its full state', () async {
    answer(200, {
      'locator': '{"chapter":2,"block":4,"offset":0}',
      'progress': 0.5,
      'finished': false,
      'deviceName': "Dana's iPad",
      'startedAt': '2026-12-15T10:00:00Z',
      'updatedAt': '2026-12-16T11:20:00Z',
    });

    final state = await ReadingStateService.get(
      'books/treasure-island.epub',
      serial: 'USB1',
    );

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/reading');
    expect(requests.single.url.queryParameters, {
      'relPath': 'books/treasure-island.epub',
      'deviceSerial': 'USB1',
    });
    expect(state.bookLocator, const BookLocator(chapter: 2, block: 4));
    expect(state.progress, 0.5);
    expect(state.deviceName, "Dana's iPad");
    expect(state.updatedAt, DateTime.utc(2026, 12, 16, 11, 20));
  });

  test('save puts locator, progress, and explicit deviceName', () async {
    answer(200, {
      'locator': '{"chapter":3,"block":1,"offset":0}',
      'progress': 0.75,
      'finished': false,
      'deviceName': 'Pixel 8',
      'updatedAt': '2026-12-16T12:00:00Z',
    });

    final state = await ReadingStateService.save(
      'books/treasure-island.epub',
      serial: 'USB1',
      locator: '{"chapter":3,"block":1,"offset":0}',
      progress: 0.75,
      deviceName: 'Pixel 8',
    );

    expect(requests.single.method, 'PUT');
    expect(requests.single.url.path, '$apiBasePath/reading');
    expect(jsonDecode(requests.single.body), {
      'relPath': 'books/treasure-island.epub',
      'deviceSerial': 'USB1',
      'locator': '{"chapter":3,"block":1,"offset":0}',
      'progress': 0.75,
      'deviceName': 'Pixel 8',
    });
    expect(state.deviceName, 'Pixel 8');
    expect(state.updatedAt, DateTime.utc(2026, 12, 16, 12));
  });

  test('save resolves a non-empty deviceName when omitted', () async {
    answer(200, {
      'locator': '{"chapter":1,"block":0,"offset":0}',
      'progress': 0.1,
      'finished': false,
      'deviceName': 'Android device',
      'updatedAt': '2026-12-16T12:05:00Z',
    });

    await ReadingStateService.save(
      'books/treasure-island.epub',
      locator: '{"chapter":1,"block":0,"offset":0}',
      progress: 0.1,
    );

    final sent = jsonDecode(requests.single.body) as Map<String, dynamic>;
    final sentName = sent['deviceName'] as String;
    expect(sentName, isNotEmpty);
    expect(
      utf8.encode(sentName).length,
      lessThanOrEqualTo(BookReaderConfig.maxDeviceNameBytes),
    );
  });

  test('trimReadingDeviceName enforces UTF-8 byte limit cleanly', () {
    final longEmoji = '📖' * 50; // 4 bytes each = 200 bytes
    final trimmed = trimReadingDeviceName(longEmoji);
    expect(
      utf8.encode(trimmed).length,
      lessThanOrEqualTo(BookReaderConfig.maxDeviceNameBytes),
    );
    expect(trimmed.length, greaterThan(0));
  });

  for (final (name, call) in <(String, Future<Object?> Function())>[
    ('get', () => ReadingStateService.get('books/a.epub')),
    (
      'save',
      () => ReadingStateService.save(
        'books/a.epub',
        locator: '{"chapter":0,"block":0,"offset":0}',
        progress: 0,
        deviceName: 'Phone',
      ),
    ),
  ]) {
    test('$name throws ApiException on refusal', () async {
      answer(404, {'error': 'book not found'});

      await expectLater(
        call(),
        throwsA(
          isA<ApiException>().having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
    });
  }
}
