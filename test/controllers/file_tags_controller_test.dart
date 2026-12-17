import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/file_tags_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_tag.dart';

void main() {
  test('loads tags, filters files, and prunes deleted filter ids', () async {
    var currentTags = <PhotoTag>[
      const PhotoTag(id: 1, name: 'Taxes', count: 2),
      const PhotoTag(id: 2, name: 'Receipts', count: 1),
    ];
    List<int>? lastFilterIds;
    List<String>? lastSerials;

    final controller = FileTagsController(
      listTags: () async => List<PhotoTag>.from(currentTags),
      deleteTag: (id) async {
        currentTags = currentTags.where((t) => t.id != id).toList();
      },
      renameTag: (id, name) async {
        currentTags = [
          for (final t in currentTags)
            if (t.id == id)
              PhotoTag(id: t.id, name: name, count: t.count)
            else
              t,
        ];
        return currentTags.firstWhere((t) => t.id == id);
      },
      applyTags: (files, {add = const [], remove = const []}) async =>
          const PhotoTagsApplied(
            tagged: 1,
            tags: [PhotoTag(id: 3, name: 'House')],
          ),
      listTagsOnFile: (file) async => const [PhotoTag(id: 1, name: 'Taxes')],
      listFilesByTag: (tagIds, {serials}) async {
        lastFilterIds = tagIds;
        lastSerials = serials;
        return [
          FileNode(
            name: 'tax.pdf',
            size: 100,
            isDir: false,
            deviceName: 'Internal',
            devicePath: '',
            deviceSerial: '',
            dirPath: 'docs/tax.pdf',
          ),
        ];
      },
    );
    addTearDown(controller.dispose);

    await controller.load();
    expect(controller.hasLoaded, isTrue);
    expect(controller.tagItems.map((t) => t.name), ['Taxes', 'Receipts']);

    controller.setFilterTag(1, true);
    controller.setFilterTag(2, true);
    expect(controller.selectedTagIds, [1, 2]);
    expect(controller.activeFilterItems.map((f) => f.label), [
      'Taxes',
      'Receipts',
    ]);

    final matches = await controller.listMatchingFiles(serials: ['']);
    expect(lastFilterIds, [1, 2]);
    expect(lastSerials, ['']);
    expect(matches.single.name, 'tax.pdf');

    // Renaming tag 1 updates the active filter label.
    expect(await controller.rename(1, '2026 Taxes'), isNull);
    expect(controller.activeFilterItems.first.label, '2026 Taxes');

    // Deleting tag 2 prunes it from the active filter automatically.
    expect(await controller.remove(2), isNull);
    expect(controller.selectedTagIds, [1]);

    controller.clearFilterTag(1);
    expect(controller.hasFilter, isFalse);
  });

  test('loads item tags and applies changes', () async {
    var itemTags = <PhotoTag>[const PhotoTag(id: 1, name: 'Taxes')];
    final controller = FileTagsController(
      listTags: () async => itemTags,
      listTagsOnFile: (_) async => List<PhotoTag>.from(itemTags),
      applyTags: (files, {add = const [], remove = const []}) async {
        itemTags = [
          for (final t in itemTags)
            if (!remove.contains(t.id)) t,
          for (final name in add) PhotoTag(id: 9, name: name),
        ];
        return PhotoTagsApplied(
          tagged: files.length,
          tags: [for (final name in add) PhotoTag(id: 9, name: name)],
        );
      },
    );
    addTearDown(controller.dispose);

    const target = (serial: '', relPath: 'docs/tax.pdf');
    await controller.loadItem(target);
    expect(controller.itemTagItems.single.name, 'Taxes');

    final applied = await controller.apply([target], add: ['Urgent']);
    expect(applied?.tagged, 1);
    expect(controller.itemTagItems.map((t) => t.name), ['Taxes', 'Urgent']);

    controller.clearItem();
    expect(controller.item, isNull);
    expect(controller.itemTags, isEmpty);
  });
}
