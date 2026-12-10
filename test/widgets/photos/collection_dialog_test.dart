import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/collection_rules.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/photos/collection_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoTagItem;

import '../../support/tap_target_guidelines.dart' show setViewport;

/// #3570: the dialog that makes a collection or edits its rules.
void main() {
  /// Opens the dialog from a button and records what it popped with.
  Future<List<CollectionDialogResult?>> open(
    WidgetTester tester, {
    CollectionRules? initial,
    Future<List<CollectionExclusion>> Function()? loadExclusions,
    Future<void> Function(CollectionExclusion photo)? onRestore,
    List<PhotoTagItem> tags = const [],
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    final results = <CollectionDialogResult?>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => results.add(
                await CollectionDialog.show(
                  context,
                  initial: initial,
                  loadExclusions: loadExclusions,
                  onRestore: onRestore,
                  isNameTaken: (name) => name == 'Trips',
                  tags: tags,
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

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('a preset pops straight away (${size.width})', (tester) async {
      final results = await open(tester, size: size);
      expect(tester.takeException(), isNull);
      await tester.tap(
        find.byKey(const ValueKey('collection_preset_screenshots')),
      );
      await tester.pumpAndSettle();
      expect(results.single!.preset, 'screenshots');
    });
  }

  testWidgets('a new one needs a free name and a rule', (tester) async {
    final results = await open(tester);
    final save = find.byKey(const ValueKey('collection_save'));

    await tester.tap(save);
    await tester.pump();
    expect(find.text(Errors.collectionNeedsName), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('collection_name')),
      'Trips',
    );
    await tester.tap(save);
    await tester.pump();
    expect(find.text(Errors.albumNameTaken), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('collection_name')),
      'Receipts',
    );
    await tester.tap(save);
    await tester.pump();
    expect(find.text(Errors.collectionNeedsRule), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('collection_name_patterns')),
      'receipt',
    );
    await tester.tap(save);
    await tester.pumpAndSettle();
    final result = results.single!;
    expect(result.preset, isNull);
    expect(result.name, 'Receipts');
    expect(result.rules.namePatterns, ['receipt']);
  });

  testWidgets('editing lists the photos taken out and puts one back', (
    tester,
  ) async {
    const photo = CollectionExclusion(deviceSerial: '', relPath: 'a/b.png');
    final restored = <CollectionExclusion>[];
    final results = await open(
      tester,
      initial: const CollectionRules(fileTypes: ['png']),
      loadExclusions: () async => [photo],
      onRestore: (p) async => restored.add(p),
    );
    expect(find.byKey(const ValueKey('collection_name')), findsNothing);
    expect(find.text('b.png'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('collection_exclusion_restore_:a/b.png')),
    );
    await tester.tap(
      find.byKey(const ValueKey('collection_exclusion_restore_:a/b.png')),
    );
    await tester.pumpAndSettle();
    expect(restored, [photo]);
    expect(find.text('b.png'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('collection_save')));
    await tester.pumpAndSettle();
    expect(results.single!.rules.fileTypes, ['png']);
  });

  testWidgets('the tag rule offers the account\'s tags and saves their ids '
      '(#4541)', (tester) async {
    final results = await open(
      tester,
      initial: const CollectionRules(tags: [1]),
      tags: const [
        PhotoTagItem(id: '1', name: 'Garden'),
        PhotoTagItem(id: '2', name: 'Mom'),
      ],
    );
    await tester.ensureVisible(find.byKey(const ValueKey('collection_tag_2')));
    await tester.tap(find.byKey(const ValueKey('collection_tag_2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('collection_save')));
    await tester.pumpAndSettle();
    expect(results.single!.rules.tags, [1, 2]);
  });
}
