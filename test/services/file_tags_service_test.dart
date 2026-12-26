import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/file_tags_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The `/files/tags` and `/files/by-tag` routes (#337).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  Matcher throwsStatus(int status) => throwsA(
    isA<ApiException>().having((e) => e.statusCode, 'status', status),
  );

  test('lists tags with readable item counts', () async {
    answer(200, [
      {'id': 1, 'name': 'Taxes', 'count': 3, 'createdAt': '2026-12-01'},
      {'id': 2, 'name': 'House', 'count': 0, 'createdAt': '2026-12-02'},
    ]);

    final tags = await FileTagsService.listTags();

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/files/tags');
    expect(tags.map((t) => (t.id, t.name, t.count)), [
      (1, 'Taxes', 3),
      (2, 'House', 0),
    ]);
  });

  test('creates, renames, and deletes a tag', () async {
    answer(201, {'id': 4, 'name': 'Receipts', 'createdAt': '2026-12-09'});
    final created = await FileTagsService.createTag('Receipts');
    expect(requests.last.method, 'POST');
    expect(requests.last.url.path, '$apiBasePath/files/tags');
    expect(jsonDecode(requests.last.body), {'name': 'Receipts'});
    expect((created.id, created.name), (4, 'Receipts'));

    answer(200, {'id': 4, 'name': '2026 Receipts', 'createdAt': '2026-12-09'});
    final renamed = await FileTagsService.renameTag(4, '2026 Receipts');
    expect(requests.last.method, 'PATCH');
    expect(requests.last.url.path, '$apiBasePath/files/tags/4');
    expect(renamed.name, '2026 Receipts');

    answer(204, null);
    await FileTagsService.deleteTag(4);
    expect(requests.last.method, 'DELETE');
    expect(requests.last.url.path, '$apiBasePath/files/tags/4');
  });

  test('applies and removes tags on files and folders', () async {
    answer(200, {
      'tagged': 2,
      'skipped': 0,
      'tags': [
        {'id': 7, 'name': 'Taxes', 'createdAt': '2026-12-09'},
      ],
    });

    final applied = await FileTagsService.applyTags(
      [(serial: '', relPath: 'tax.pdf'), (serial: 'USB1', relPath: 'projects')],
      add: ['Taxes'],
      remove: [2],
    );

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/files/tags/apply');
    expect(jsonDecode(requests.single.body), {
      'files': [
        {'deviceSerial': '', 'relPath': 'tax.pdf'},
        {'deviceSerial': 'USB1', 'relPath': 'projects'},
      ],
      'add': ['Taxes'],
      'remove': [2],
    });
    expect(applied.tagged, 2);
    expect(applied.tags.single.id, 7);
  });

  test("lists the caller's tags on one file", () async {
    answer(200, [
      {'id': 1, 'name': 'Taxes', 'createdAt': '2026-12-09'},
    ]);

    final tags = await FileTagsService.listTagsOnFile((
      serial: 'USB1',
      relPath: 'docs/my tax.pdf',
    ));

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/files/tags/item');
    expect(requests.single.url.queryParameters, {
      'serial': 'USB1',
      'relPath': 'docs/my tax.pdf',
    });
    expect(tags.single.name, 'Taxes');
  });

  test('lists files by multiple tags and serials', () async {
    answer(200, [
      {
        'name': 'tax.pdf',
        'size': 1024,
        'isDir': false,
        'deviceName': 'Internal',
        'devicePath': '/internal',
        'deviceSerial': '',
        'dirPath': 'docs/tax.pdf',
      },
    ]);

    final nodes = await FileTagsService.listFilesByTag(
      [1, 3],
      serials: ['', 'USB1'],
    );

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/files/by-tag');
    expect(requests.single.url.queryParametersAll, {
      'tag': ['1', '3'],
      'serial': ['', 'USB1'],
    });
    expect(nodes.single.name, 'tax.pdf');
    expect(nodes.single.apiPath, 'docs/tax.pdf');
  });

  test(
    'maps a duplicate tag name 409 to ApiException for Errors.fileTag',
    () async {
      answer(409, {'error': 'you already have a tag with that name'});

      await expectLater(FileTagsService.createTag('Taxes'), throwsStatus(409));
      expect(
        Errors.fileTag(ApiException(409, 'create file tag'), 'create the tag'),
        Errors.photoTagNameTaken,
      );
    },
  );
}
