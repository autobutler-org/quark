import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/shared_library_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The household's shared library over the wire (#4181): its setting, and
/// moving photos into it and back out.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  const on = {
    'enabled': true,
    'path': 'groups/everyone/Shared library',
    'groupId': 1,
    'groupName': 'everyone',
  };

  test('reads where the library is and who is in it', () async {
    answer(200, on);

    final library = await SharedLibraryService.get();

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/settings/shared-library');
    expect(library.enabled, isTrue);
    expect(library.path, 'groups/everyone/Shared library');
    expect(library.groupId, 1);
  });

  test('reads a library that is off', () async {
    answer(200, {'enabled': false});

    expect((await SharedLibraryService.get()).enabled, isFalse);
  });

  // A phone backing up into the library has to know the difference between
  // "off" and "no answer".
  test(
    'a refusal and a broken answer throw instead of reading as off',
    () async {
      answer(500, <String, dynamic>{});
      await expectLater(
        SharedLibraryService.get(),
        throwsA(isA<ApiException>()),
      );

      answer(200, {'enabled': true});
      await expectLater(SharedLibraryService.get(), throwsFormatException);
    },
  );

  test('turns the library on for one group, and off', () async {
    answer(200, on);
    await SharedLibraryService.set(enabled: true, groupId: 7);
    await SharedLibraryService.set(enabled: true);
    await SharedLibraryService.set(enabled: false);

    expect(requests.map((r) => r.method), everyElement('PUT'));
    expect(requests.map((r) => r.url.path).toSet(), {
      '$apiBasePath/settings/shared-library',
    });
    expect(requests.map((r) => jsonDecode(r.body)), [
      {'enabled': true, 'groupId': 7},
      {'enabled': true},
      {'enabled': false},
    ]);
  });

  test('moves photos and says which it skipped', () async {
    answer(200, {
      'moved': [
        {
          'serial': '',
          'relPath': 'users/a/Photos/x.jpg',
          'newSerial': '',
          'newPath': 'groups/everyone/Shared library/2026/08/x.jpg',
        },
      ],
      'skipped': [
        {'serial': 'USB', 'relPath': 'y.jpg', 'reason': 'read_only'},
      ],
    });

    final result = await SharedLibraryService.move(
      add: true,
      photos: [
        (serial: '', relPath: 'users/a/Photos/x.jpg'),
        (serial: 'USB', relPath: 'y.jpg'),
      ],
    );

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/photos/shared-library');
    expect(jsonDecode(requests.single.body), {
      'action': 'add',
      'photos': [
        {'serial': '', 'relPath': 'users/a/Photos/x.jpg'},
        {'serial': 'USB', 'relPath': 'y.jpg'},
      ],
    });
    expect(result.moved, [(serial: '', relPath: 'users/a/Photos/x.jpg')]);
    expect(result.skipped, [
      (serial: 'USB', relPath: 'y.jpg', reason: 'read_only'),
    ]);
  });

  test('a move sends remove, and says the library is off for a 404', () async {
    answer(404, {'error': 'off'});

    await expectLater(
      SharedLibraryService.move(
        add: false,
        photos: [(serial: '', relPath: 'x.jpg')],
      ),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          Errors.sharedLibraryOff,
        ),
      ),
    );
    expect(
      (jsonDecode(requests.single.body) as Map<String, dynamic>)['action'],
      'remove',
    );
  });
}
