import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/known_files_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// What folder backup asks the Quark before sending a file (#5577).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  test('asks which hashes are known and reads where the files are', () async {
    answer(200, {
      'known': [
        {
          'hash': 'bbb',
          'serial': '',
          'path': 'users/ada/tax.pdf',
          'inHome': true,
        },
        {
          'hash': 'ccc',
          'serial': 'USB-1',
          'path': 'shared/a.pdf',
          'inHome': false,
        },
        'not an entry',
      ],
    });

    final known = await KnownFilesService.knownFiles(['aaa', 'bbb', 'ccc']);

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/files/known-hashes');
    expect(jsonDecode(requests.single.body), {
      'hashes': ['aaa', 'bbb', 'ccc'],
    });
    expect(known.keys, {'bbb', 'ccc'});
    expect(known['bbb']!.path, 'users/ada/tax.pdf');
    expect(known['bbb']!.serial, '');
    expect(known['bbb']!.inHome, isTrue);
    expect(known['ccc']!.serial, 'USB-1');
    expect(known['ccc']!.inHome, isFalse);
  });

  test('asks about each hash once, a thousand to a request', () async {
    answer(200, {'known': <Object>[]});

    await KnownFilesService.knownFiles([
      for (var i = 0; i < 1500; i++) 'hash$i',
      'hash0',
    ]);

    final sizes = [
      for (final request in requests)
        ((jsonDecode(request.body) as Map<String, dynamic>)['hashes'] as List)
            .length,
    ];
    expect(sizes, [1000, 500]);
  });

  test('asks nothing about no hashes', () async {
    expect(await KnownFilesService.knownFiles(const []), isEmpty);
    expect(requests, isEmpty);
  });

  test('a refusal is an ApiException', () async {
    answer(400, {'error': 'invalid hashes'});

    expect(
      KnownFilesService.knownFiles(['aaa']),
      throwsA(isA<ApiException>().having((e) => e.statusCode, 'status', 400)),
    );
  });
}
