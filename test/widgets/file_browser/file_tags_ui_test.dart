import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/file_tags_controller.dart';
import 'package:quark/models/file_node.dart';
import 'package:quark/models/photo_tag.dart';
import 'package:quark/widgets/file_browser/file_browser_view.dart';
import 'package:quark/widgets/file_browser/file_browser_view/file_menu.dart';
import 'package:quark/widgets/file_browser/file_tag_filter_sheet.dart';
import 'package:quark/widgets/file_browser/file_tag_sheet.dart';
import 'package:quark/widgets/file_browser/file_tags_manage_sheet.dart';
import 'package:quark_widgets/quark_widgets.dart';

FileNode _node(String path, {bool isDir = false}) => FileNode(
  name: path.split('/').last,
  size: 100,
  isDir: isDir,
  deviceName: 'Internal',
  devicePath: '',
  deviceSerial: '',
  dirPath: path,
);

void main() {
  testWidgets(
    'FileMenu offers Tags on regular files and folders, not archives or structural roots',
    (tester) async {
      FileMenuAction? dispatched;
      await tester.pumpWidget(
        MaterialApp(
          theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
          home: Builder(
            builder: (context) {
              final regular = FileMenu(
                item: _node('users/ann/tax.pdf'),
                menuActions: FileBrowserView.defaultMenuActions,
                extractingPaths: const {},
                inArchive: false,
                isSearchMode: false,
                onDispatchMenuAction: (_, _, action) => dispatched = action,
              ).entries(context);
              final folder = FileMenu(
                item: _node('users/ann/projects', isDir: true),
                menuActions: FileBrowserView.defaultMenuActions,
                extractingPaths: const {},
                inArchive: false,
                isSearchMode: false,
                onDispatchMenuAction: (_, _, _) {},
              ).entries(context);
              final archive = FileMenu(
                item: _node('zip/entry.txt'),
                menuActions: FileBrowserView.defaultMenuActions,
                extractingPaths: const {},
                inArchive: true,
                isSearchMode: false,
                onDispatchMenuAction: (_, _, _) {},
              ).entries(context);
              final usersRoot = FileMenu(
                item: _node('users', isDir: true),
                menuActions: FileBrowserView.defaultMenuActions,
                extractingPaths: const {},
                inArchive: false,
                isSearchMode: false,
                onDispatchMenuAction: (_, _, _) {},
              ).entries(context);

              final tagEntry = regular.firstWhere(
                (e) => e.key == const ValueKey('file_menu_tags'),
              );
              expect(tagEntry.label, 'Tags');
              tagEntry.onSelected?.call();

              expect(
                folder.any((e) => e.key == const ValueKey('file_menu_tags')),
                isTrue,
              );
              expect(
                archive.any((e) => e.key == const ValueKey('file_menu_tags')),
                isFalse,
              );
              expect(
                usersRoot.any((e) => e.key == const ValueKey('file_menu_tags')),
                isFalse,
              );
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(dispatched, FileMenuAction.tags);
    },
  );

  testWidgets('FileTagSheet adds and removes tags on a file', (tester) async {
    var tags = <PhotoTag>[const PhotoTag(id: 1, name: 'Taxes', count: 1)];
    var onFile = <PhotoTag>[const PhotoTag(id: 1, name: 'Taxes')];
    var changedCount = 0;

    final controller = FileTagsController(
      listTags: () async => List<PhotoTag>.from(tags),
      listTagsOnFile: (_) async => List<PhotoTag>.from(onFile),
      applyTags: (files, {add = const [], remove = const []}) async {
        onFile = [
          for (final t in onFile)
            if (!remove.contains(t.id)) t,
          for (final name in add) PhotoTag(id: 2, name: name),
        ];
        tags = List<PhotoTag>.from(onFile);
        return PhotoTagsApplied(
          tagged: files.length,
          tags: [for (final name in add) PhotoTag(id: 2, name: name)],
        );
      },
    );
    addTearDown(controller.dispose);
    await controller.load();
    await controller.loadItem((serial: '', relPath: 'tax.pdf'));

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: FileTagSheet(
            controller: controller,
            files: const [(serial: '', relPath: 'tax.pdf')],
            onChanged: () => changedCount++,
          ),
        ),
      ),
    );

    expect(find.text('Taxes'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('photo_tag_editor_field')),
      'Important',
    );
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('photo_tag_editor_add')));
    await tester.pumpAndSettle();

    expect(changedCount, 1);
    expect(find.text('Important'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('photo_tag_chip_remove_1')));
    await tester.pumpAndSettle();

    expect(changedCount, 2);
    expect(find.text('Taxes'), findsNothing);
  });

  testWidgets('FileTagFilterSheet toggles tags and manages tags', (
    tester,
  ) async {
    var tags = <PhotoTag>[
      const PhotoTag(id: 1, name: 'Taxes', count: 3),
      const PhotoTag(id: 2, name: 'House', count: 1),
    ];
    var filterChanges = 0;
    var manageOpened = false;

    final controller = FileTagsController(
      listTags: () async => List<PhotoTag>.from(tags),
      deleteTag: (id) async {
        tags = tags.where((t) => t.id != id).toList();
      },
    );
    addTearDown(controller.dispose);
    await controller.load();

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: FileTagFilterSheet(
            controller: controller,
            onFilterChanged: () => filterChanges++,
            onManageTags: () => manageOpened = true,
          ),
        ),
      ),
    );

    await tester.tap(
      find.byKey(const ValueKey('file_tag_filter_picker_tag_1')),
    );
    await tester.pump();
    expect(controller.selectedTagIds, [1]);
    expect(filterChanges, 1);

    await tester.tap(
      find.byKey(const ValueKey('file_tag_filter_picker_manage')),
    );
    await tester.pump();
    expect(manageOpened, isTrue);

    // FileTagsManageSheet confirms and removes a tag with file-worded copy.
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(body: FileTagsManageSheet(controller: controller)),
      ),
    );
    expect(find.text('3 items'), findsOneWidget);
    expect(find.text('1 item'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('photo_tag_remove_2')));
    await tester.pumpAndSettle();
    expect(find.textContaining('every file and folder'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('file_tag_remove_confirm')));
    await tester.pumpAndSettle();
    expect(find.text('House'), findsNothing);
  });
}
