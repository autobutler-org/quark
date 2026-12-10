import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/auto_add_rule.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/models/photo_album.dart';
import 'package:quark/models/photo_folders.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/photos/auto_add_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// #3568: the dialog that sets, pauses or removes an album's auto-add rule.
void main() {
  /// Opens the dialog from a button and records what it popped with.
  Future<List<AutoAddDialogResult?>> open(
    WidgetTester tester, {
    AutoAddRule? initial,
    bool initialPaused = false,
    Future<CollectionFolder?> Function()? pickFolder,
    List<String> tags = const [],
    String? tagsError,
    Future<List<PhotoAlbumItem>> Function()? loadLog,
    Future<List<CollectionExclusion>> Function()? loadExclusions,
    Future<void> Function(CollectionExclusion photo)? onRestore,
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    final results = <AutoAddDialogResult?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => results.add(
                await AutoAddDialog.show(
                  context,
                  initial: initial,
                  initialPaused: initialPaused,
                  pickFolder: pickFolder,
                  tags: tags,
                  tagsError: tagsError,
                  loadLog: loadLog,
                  loadExclusions: loadExclusions,
                  onRestore: onRestore,
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    return results;
  }

  testWidgets('a new rule needs a date or a folder, then saves it', (
    tester,
  ) async {
    final results = await open(
      tester,
      pickFolder: () async => const CollectionFolder(
        serial: 'USB1',
        path: 'DCIM',
        label: 'DCIM',
        driveName: 'Another drive',
      ),
    );
    expect(find.byKey(const ValueKey('auto_add_remove')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('auto_add_save')));
    await tester.pump();
    expect(find.text(Errors.autoAddNeedsRule), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('auto_add_add_folder')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('auto_add_save')));
    await tester.pumpAndSettle();
    final result = results.single!;
    expect(result.paused, isFalse);
    expect(result.rule!.folders.single.serial, 'USB1');
    expect(result.rule!.folders.single.path, 'DCIM');
  });

  testWidgets('a rule of the account\'s tags alone saves them, and keeps '
      'the tags an existing rule named (#4568)', (tester) async {
    final results = await open(
      tester,
      tags: const ['Garden', 'Summer'],
      initial: const AutoAddRule(tags: ['Garden']),
    );
    final summer = find.byKey(const ValueKey('auto_add_tag_Summer'));
    await tester.ensureVisible(summer);
    await tester.tap(summer);
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('auto_add_save')));
    await tester.pumpAndSettle();
    final rule = results.single!.rule!;
    expect(rule.tags, ['Garden', 'Summer']);
    expect(rule.folders, isEmpty);
    expect(rule.from, isNull);
  });

  testWidgets(
    'surfaces a tag load error in error color while keeping already-picked tags',
    (tester) async {
      await open(
        tester,
        tagsError: "Couldn't load your tags.",
        initial: const AutoAddRule(tags: ['Garden']),
      );
      final errorFinder = find.text("Couldn't load your tags.");
      expect(errorFinder, findsOneWidget);
      expect(find.text('You have no tags yet.'), findsNothing);
      final context = tester.element(errorFinder);
      expect(
        tester.widget<Text>(errorFinder).style?.color,
        QuarkTokens.of(context).error,
      );
      expect(find.byKey(const ValueKey('auto_add_tag_Garden')), findsOneWidget);
    },
  );

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('an existing rule shows its log and what was taken out, and '
        'can be stopped (${size.width})', (tester) async {
      final restored = <String>[];
      final results = await open(
        tester,
        size: size,
        initial: AutoAddRule(
          from: DateTime(2024, 7, 1),
          folders: const [PhotoFolderRule(serial: '', path: 'DCIM/Garden')],
        ),
        initialPaused: true,
        loadLog: () async => [
          PhotoAlbumItem(
            id: 1,
            albumId: 7,
            deviceSerial: '',
            relPath: 'DCIM/Garden/rose.jpg',
            addedAt: DateTime.utc(2024, 7, 5),
            autoAdded: true,
          ),
        ],
        loadExclusions: () async => const [
          CollectionExclusion(
            deviceSerial: '',
            relPath: 'DCIM/Garden/weed.jpg',
          ),
        ],
        onRestore: (photo) async => restored.add(photo.relPath),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('rose.jpg'), findsOneWidget);
      expect(find.text('weed.jpg'), findsOneWidget);
      expect(
        tester
            .widget<SwitchListTile>(
              find.byKey(const ValueKey('auto_add_paused')),
            )
            .value,
        isTrue,
      );

      final putBack = find.byKey(
        const ValueKey('collection_exclusion_restore_:DCIM/Garden/weed.jpg'),
      );
      await tester.ensureVisible(putBack);
      await tester.tap(putBack);
      await tester.pumpAndSettle();
      expect(restored, ['DCIM/Garden/weed.jpg']);
      expect(find.text('weed.jpg'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('auto_add_remove')));
      await tester.pumpAndSettle();
      expect(results.single!.rule, isNull);
    });
  }

  testWidgets('restoring an excluded photo reloads the auto-add log', (
    tester,
  ) async {
    var restored = false;
    var logLoads = 0;
    await open(
      tester,
      initial: const AutoAddRule(
        folders: [PhotoFolderRule(serial: '', path: 'DCIM/Garden')],
      ),
      loadLog: () async {
        logLoads++;
        return [
          PhotoAlbumItem(
            id: 1,
            albumId: 7,
            deviceSerial: '',
            relPath: 'DCIM/Garden/rose.jpg',
            addedAt: DateTime.utc(2024, 7, 5),
            autoAdded: true,
          ),
          if (restored)
            PhotoAlbumItem(
              id: 2,
              albumId: 7,
              deviceSerial: '',
              relPath: 'DCIM/Garden/weed.jpg',
              addedAt: DateTime.utc(2024, 7, 6),
              autoAdded: true,
            ),
        ];
      },
      loadExclusions: () async => const [
        CollectionExclusion(deviceSerial: '', relPath: 'DCIM/Garden/weed.jpg'),
      ],
      onRestore: (_) async => restored = true,
    );

    expect(logLoads, 1);
    expect(
      find.descendant(
        of: find.byType(AutoAddLogList),
        matching: find.text('weed.jpg'),
      ),
      findsNothing,
    );

    final putBack = find.byKey(
      const ValueKey('collection_exclusion_restore_:DCIM/Garden/weed.jpg'),
    );
    await tester.ensureVisible(putBack);
    await tester.tap(putBack);
    await tester.pumpAndSettle();

    expect(logLoads, 2);
    expect(putBack, findsNothing);
    expect(
      find.descendant(
        of: find.byType(AutoAddLogList),
        matching: find.text('weed.jpg'),
      ),
      findsOneWidget,
    );
  });

  testWidgets(
    'a date range ending before it starts shows an inline error and keeps edits',
    (tester) async {
      final results = await open(
        tester,
        initial: AutoAddRule(
          from: DateTime(2024, 7, 10),
          to: DateTime(2024, 7, 1),
        ),
        pickFolder: () async => const CollectionFolder(
          serial: '',
          path: 'DCIM/Garden',
          label: 'Garden',
          driveName: '',
        ),
      );

      await tester.tap(find.byKey(const ValueKey('auto_add_add_folder')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('auto_add_save')));
      await tester.pump();

      expect(results, isEmpty);
      expect(find.text(Errors.autoAddRuleInvalid), findsOneWidget);
      expect(find.byKey(const ValueKey('auto_add_folder_0')), findsOneWidget);

      // Clearing the conflicting end date clears the error and lets Save succeed
      // with the user's added folder intact.
      await tester.tap(find.byKey(const ValueKey('auto_add_to_clear')));
      await tester.pump();
      expect(find.text(Errors.autoAddRuleInvalid), findsNothing);

      await tester.tap(find.byKey(const ValueKey('auto_add_save')));
      await tester.pumpAndSettle();
      final result = results.single!;
      expect(result.rule!.from, DateTime(2024, 7, 10));
      expect(result.rule!.to, isNull);
      expect(result.rule!.folders.single.path, 'DCIM/Garden');
    },
  );
}
