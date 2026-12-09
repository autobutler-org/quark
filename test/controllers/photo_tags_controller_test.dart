import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/photo_tags_controller.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The photo tags controller (#3567) against fake service calls: the tag
/// list, the tags on one photo, and apply, rename and remove.
void main() {
  const photo = (serial: '', relPath: 'a.jpg');

  late List<PhotoTag> serverTags;
  late List<PhotoTagOnPhoto> serverPhotoTags;
  late List<String> calls;
  Object? failWith;

  setUp(() {
    serverTags = const [PhotoTag(id: 1, name: 'receipts', count: 2)];
    serverPhotoTags = const [
      PhotoTagOnPhoto(id: 1, name: 'receipts', owner: 'me', mine: true),
      PhotoTagOnPhoto(id: 9, name: 'taxes', owner: 'bob', mine: false),
    ];
    calls = [];
    failWith = null;
  });

  PhotoTagsController build({
    ListPhotoTagsFn? listTags,
    ListTagsOnPhotoFn? listTagsOnPhoto,
  }) => PhotoTagsController(
    listTags:
        listTags ??
        () async {
          calls.add('list');
          return serverTags;
        },
    listTagsOnPhoto:
        listTagsOnPhoto ??
        (target) async {
          calls.add('photo ${target.relPath}');
          return serverPhotoTags;
        },
    applyTags: (photos, {add = const [], remove = const []}) async {
      calls.add('apply ${photos.length} +$add -$remove');
      if (failWith != null) throw failWith!;
      serverTags = [...serverTags, const PhotoTag(id: 7, name: 'garden')];
      return const PhotoTagsApplied(
        tagged: 1,
        tags: [PhotoTag(id: 7, name: 'garden')],
      );
    },
    renameTag: (id, name) async {
      calls.add('rename $id $name');
      if (failWith != null) throw failWith!;
      return PhotoTag(id: id, name: name);
    },
    deleteTag: (id) async {
      calls.add('delete $id');
      if (failWith != null) throw failWith!;
    },
  );

  test('loads the tags and maps them for the package', () async {
    final controller = build();

    await controller.load();

    expect(controller.hasLoaded, isTrue);
    expect(controller.error, isNull);
    expect(controller.tagItems, const [
      PhotoTagItem(id: '1', name: 'receipts', count: 2),
    ]);
  });

  test('a failed load keeps the rows it had and says why', () async {
    var fail = false;
    final controller = build(
      listTags: () async {
        if (fail) throw const ApiException(500);
        return serverTags;
      },
    );
    await controller.load();

    fail = true;
    await controller.load();

    expect(controller.error, isA<ApiException>());
    expect(controller.hasLoaded, isTrue);
    expect(controller.tags.single.name, 'receipts');
  });

  test('a slow load cannot overwrite a newer one', () async {
    final first = Completer<List<PhotoTag>>();
    var call = 0;
    final controller = build(
      listTags: () => ++call == 1
          ? first.future
          : Future.value(const [PhotoTag(id: 2, name: 'new')]),
    );

    final slow = controller.load();
    await controller.load();
    first.complete(const [PhotoTag(id: 1, name: 'old')]);
    await slow;

    expect(controller.tags.single.name, 'new');
  });

  test("another account's tag on a photo carries its owner", () async {
    final controller = build();

    await controller.loadPhoto(photo);

    expect(controller.photo, photo);
    expect(controller.photoTagItems, const [
      PhotoTagItem(id: '1', name: 'receipts'),
      PhotoTagItem(id: '9', name: 'taxes', ownerName: 'bob'),
    ]);
    expect(controller.photoTagItems.map((t) => t.isOwn), [true, false]);

    controller.clearPhoto();
    expect(controller.photo, isNull);
    expect(controller.photoTags, isEmpty);
  });

  test('apply sends the change and lists the tags again', () async {
    final controller = build();
    await controller.loadPhoto(photo);
    calls.clear();

    final applied = await controller.apply([photo], add: ['garden']);

    expect(applied?.tags.single.id, 7);
    expect(calls, ['apply 1 +[garden] -[]', 'list', 'photo a.jpg']);
    expect(controller.tags.map((t) => t.name), ['receipts', 'garden']);
    expect(controller.isApplying, isFalse);
  });

  test('a refused apply throws for the page to word', () async {
    final controller = build();
    failWith = const ApiException(409);

    await expectLater(
      controller.apply([photo], add: ['garden']),
      throwsA(isA<ApiException>()),
    );

    expect(calls, ['apply 1 +[garden] -[]']);
    expect(controller.isApplying, isFalse);
  });

  test('a second apply while one is in flight is ignored', () async {
    final gate = Completer<void>();
    final controller = PhotoTagsController(
      listTags: () async => serverTags,
      applyTags: (photos, {add = const [], remove = const []}) async {
        calls.add('apply');
        await gate.future;
        return const PhotoTagsApplied();
      },
    );

    final first = controller.apply([photo], remove: [1]);
    expect(controller.isApplying, isTrue);
    expect(await controller.apply([photo], remove: [1]), isNull);
    gate.complete();
    await first;

    expect(calls, ['apply']);
  });

  test('rename and remove reload and report success as null', () async {
    final controller = build();

    expect(await controller.rename(1, 'Receipts'), isNull);
    expect(await controller.remove(1), isNull);

    expect(calls, ['rename 1 Receipts', 'list', 'delete 1', 'list']);
    expect(controller.busyTagIds, isEmpty);
  });

  test('a taken name comes back for Errors.photoTag to word', () async {
    final controller = build();
    failWith = const ApiException(409);

    final error = await controller.rename(1, 'garden');

    expect(Errors.photoTag(error, 'rename the tag'), Errors.photoTagNameTaken);
    expect(calls, ['rename 1 garden']);
  });

  test('a tag is busy while its change is in flight', () async {
    final gate = Completer<void>();
    final controller = PhotoTagsController(
      listTags: () async => serverTags,
      deleteTag: (id) async {
        calls.add('delete $id');
        await gate.future;
      },
    );

    final first = controller.remove(1);
    expect(controller.busyTagIds, {1});
    expect(await controller.remove(1), isNull);
    gate.complete();
    await first;

    expect(calls, ['delete 1']);
    expect(controller.busyTagIds, isEmpty);
  });

  test('nothing notifies after dispose', () async {
    final gate = Completer<List<PhotoTag>>();
    final controller = build(listTags: () => gate.future);

    final load = controller.load();
    controller.dispose();
    gate.complete(serverTags);

    await expectLater(load, completes);
  });
}
