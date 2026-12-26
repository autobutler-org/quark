import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/api_base_path.dart';
import 'package:quark/services/photo_tags_service.dart';
import 'package:quark/utils/error_text.dart';

import '../support/fake_quark_http.dart';

/// The `/photos/tags` routes (#3567), and which refusals get the app's copy
/// rather than the Quark's.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  useFakeQuark();

  Matcher throwsStatus(int status) => throwsA(
    isA<ApiException>().having((e) => e.statusCode, 'status', status),
  );

  test('lists the tags with their counts', () async {
    answer(200, [
      {'id': 1, 'name': 'receipts', 'count': 4, 'createdAt': '2026-12-01'},
      {'id': 2, 'name': 'garden', 'count': 0, 'createdAt': '2026-12-02'},
    ]);

    final tags = await PhotoTagsService.listTags();

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/photos/tags');
    expect(tags.map((t) => (t.id, t.name, t.count)), [
      (1, 'receipts', 4),
      (2, 'garden', 0),
    ]);
  });

  test('creates a tag by name', () async {
    answer(201, {'id': 3, 'name': 'school', 'createdAt': '2026-12-09'});

    final tag = await PhotoTagsService.createTag('school');

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/photos/tags');
    expect(jsonDecode(requests.single.body), {'name': 'school'});
    expect((tag.id, tag.name), (3, 'school'));
  });

  test('renames a tag by id', () async {
    answer(200, {'id': 3, 'name': 'School', 'createdAt': '2026-12-09'});

    final tag = await PhotoTagsService.renameTag(3, 'School');

    expect(requests.single.method, 'PATCH');
    expect(requests.single.url.path, '$apiBasePath/photos/tags/3');
    expect(jsonDecode(requests.single.body), {'name': 'School'});
    expect(tag.name, 'School');
  });

  test('deletes a tag by id', () async {
    answer(204, null);

    await PhotoTagsService.deleteTag(3);

    expect(requests.single.method, 'DELETE');
    expect(requests.single.url.path, '$apiBasePath/photos/tags/3');
  });

  test('applies names and removes ids on a batch of photos', () async {
    answer(200, {
      'tagged': 2,
      'skipped': 1,
      'tags': [
        {'id': 7, 'name': 'garden', 'createdAt': '2026-12-09'},
      ],
    });

    final applied = await PhotoTagsService.applyTags(
      [(serial: '', relPath: 'a.jpg'), (serial: 'USB1', relPath: 'b/c.jpg')],
      add: ['garden'],
      remove: [2],
    );

    expect(requests.single.method, 'POST');
    expect(requests.single.url.path, '$apiBasePath/photos/tags/apply');
    expect(jsonDecode(requests.single.body), {
      'photos': [
        {'deviceSerial': '', 'relPath': 'a.jpg'},
        {'deviceSerial': 'USB1', 'relPath': 'b/c.jpg'},
      ],
      'add': ['garden'],
      'remove': [2],
    });
    expect(applied.tagged, 2);
    expect(applied.skipped, 1);
    expect(applied.tags.single.id, 7);
  });

  test("lists every account's tags on one photo", () async {
    answer(200, [
      {'id': 1, 'name': 'receipts', 'owner': 'me', 'mine': true},
      {'id': 9, 'name': 'taxes', 'owner': 'bob', 'mine': false},
    ]);

    final tags = await PhotoTagsService.listTagsOnPhoto((
      serial: 'USB1',
      relPath: 'b/c d.jpg',
    ));

    expect(requests.single.method, 'GET');
    expect(requests.single.url.path, '$apiBasePath/photos/tags/photo');
    expect(requests.single.url.queryParameters, {
      'serial': 'USB1',
      'relPath': 'b/c d.jpg',
    });
    expect(tags.map((t) => (t.id, t.owner, t.mine)), [
      (1, 'me', true),
      (9, 'bob', false),
    ]);
  });

  test("a taken name is a 409 the app words itself", () async {
    answer(409, {'error': 'you already have a tag with that name'});

    await expectLater(
      PhotoTagsService.renameTag(3, 'garden'),
      throwsStatus(409),
    );
    await expectLater(
      PhotoTagsService.createTag('garden'),
      throwsA(
        predicate(
          (e) =>
              Errors.photoTag(e, 'rename the tag') == Errors.photoTagNameTaken,
        ),
      ),
    );
  });

  test("any other client refusal passes the Quark's text on", () async {
    answer(409, {'error': 'you can have at most 1,000 tags'});

    await expectLater(
      PhotoTagsService.applyTags([(serial: '', relPath: 'a.jpg')], add: ['x']),
      throwsA(
        isA<MessageException>().having(
          (e) => e.message,
          'message',
          'you can have at most 1,000 tags',
        ),
      ),
    );
  });

  test("a server error keeps the Quark's text out", () async {
    answer(500, {'error': 'sql: database is locked'});

    await expectLater(PhotoTagsService.listTags(), throwsStatus(500));
  });
}
