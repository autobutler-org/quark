import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Holds the value the form hands back, as a dialog would, and records it.
class _Host extends StatefulWidget {
  const _Host({
    required this.initial,
    required this.changes,
    this.onAdd,
    this.tags = const [],
    super.key,
  });

  final CollectionRulesValue initial;
  final List<CollectionRulesValue> changes;
  final VoidCallback? onAdd;
  final List<PhotoTagItem> tags;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late CollectionRulesValue _value = widget.initial;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: CollectionRulesForm(
      value: _value,
      onAddFolder: widget.onAdd,
      tags: widget.tags,
      onChanged: (next) {
        widget.changes.add(next);
        setState(() => _value = next);
      },
    ),
  );
}

const _folder = CollectionFolder(
  serial: '',
  path: 'DCIM/Screenshots',
  label: 'DCIM/Screenshots',
  driveName: 'Internal storage',
);

void main() {
  testBothViewports('lays every rule out without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: CollectionRulesForm(
          value: CollectionRulesValue(
            from: DateTime(2024, 7, 1),
            folders: const [_folder],
            folderNames: const ['Screenshots'],
            fileTypes: const ['png'],
            namePatterns: const ['Screenshot*'],
            tagIds: const ['1'],
            dimensions: const CollectionDimensions(
              minWidth: 1080,
              maxHeight: 2532,
              aspect: 0.49,
              aspectTolerance: 0.15,
            ),
          ),
          tags: [
            const PhotoTagItem(id: '1', name: 'Garden'),
            PhotoTagItem(id: '2', name: 'A very long tag name ' * 4),
          ],
          onChanged: (_) {},
          onAddFolder: () {},
          error: 'A collection needs at least one rule.',
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('DCIM/Screenshots'), findsOneWidget);
    expect(find.text('Internal storage'), findsOneWidget);
    expect(find.text('A collection needs at least one rule.'), findsOneWidget);
    expect(find.byKey(const ValueKey('collection_date_from_clear')), findsOne);
    expect(
      find.byKey(const ValueKey('collection_date_to_clear')),
      findsNothing,
    );
    for (final side in ['min_width', 'max_width', 'min_height', 'max_height']) {
      expect(
        find.byKey(ValueKey('collection_dimensions_$side')),
        findsOneWidget,
      );
    }
    expect(find.text('1080'), findsOneWidget);
    expect(find.text('2532'), findsOneWidget);
    final tall = find.byKey(
      const ValueKey('collection_dimensions_shape_phone_tall'),
    );
    expect(tester.widget<ChoiceChip>(tall).selected, isTrue);
  });

  testWidgets('size bounds and shape chips hand back the size rule', (
    tester,
  ) async {
    final changes = <CollectionRulesValue>[];
    await pumpAt(
      tester,
      _Host(initial: const CollectionRulesValue(), changes: changes),
    );
    final minWidth = find.byKey(
      const ValueKey('collection_dimensions_min_width'),
    );
    await tester.ensureVisible(minWidth);
    await tester.enterText(minWidth, '1080');
    await tester.pump();
    expect(changes.last.dimensions, const CollectionDimensions(minWidth: 1080));
    expect(changes.last.isEmpty, isFalse);

    await tester.enterText(
      find.byKey(const ValueKey('collection_dimensions_max_height')),
      '24x00',
    );
    await tester.pump();
    expect(changes.last.dimensions.maxHeight, 2400);

    final tall = find.byKey(
      const ValueKey('collection_dimensions_shape_phone_tall'),
    );
    await tester.ensureVisible(tall);
    await tester.tap(tall);
    await tester.pump();
    expect(changes.last.dimensions.aspect, 0.49);
    expect(changes.last.dimensions.aspectTolerance, 0.15);
    expect(changes.last.dimensions.minWidth, 1080);

    await tester.tap(
      find.byKey(const ValueKey('collection_dimensions_shape_any')),
    );
    await tester.pump();
    expect(changes.last.dimensions.aspect, isNull);
    expect(changes.last.dimensions.aspectTolerance, 0);

    await tester.enterText(minWidth, '');
    await tester.enterText(
      find.byKey(const ValueKey('collection_dimensions_max_height')),
      '',
    );
    await tester.pump();
    expect(changes.last.dimensions.isEmpty, isTrue);
    expect(changes.last.isEmpty, isTrue);
  });

  testWidgets('a shape the form does not offer shows as a custom one', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: CollectionRulesForm(
          value: const CollectionRulesValue(
            dimensions: CollectionDimensions(aspect: 0.6, aspectTolerance: 0.2),
          ),
          onChanged: (_) {},
        ),
      ),
    );
    final custom = find.byKey(
      const ValueKey('collection_dimensions_shape_custom'),
    );
    expect(tester.widget<ChoiceChip>(custom).selected, isTrue);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('collection_dimensions_shape_any')),
          )
          .selected,
      isFalse,
    );
  });

  testWidgets('every control hands back the rules it changed', (tester) async {
    final changes = <CollectionRulesValue>[];
    var added = 0;
    await pumpAt(
      tester,
      _Host(
        initial: CollectionRulesValue(
          from: DateTime(2024, 1, 1),
          folders: const [_folder],
        ),
        changes: changes,
        onAdd: () => added++,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('collection_match_any')));
    await tester.pump();
    expect(changes.last.matchAny, isTrue);

    await tester.tap(find.byKey(const ValueKey('collection_date_added')));
    await tester.pump();
    expect(changes.last.dateField, CollectionDateField.added);

    await tester.tap(find.byKey(const ValueKey('collection_date_from_clear')));
    await tester.pump();
    expect(changes.last.from, isNull);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('collection_folder_0')),
        matching: find.byTooltip('Remove'),
      ),
    );
    await tester.pump();
    expect(changes.last.folders, isEmpty);

    await tester.tap(find.byKey(const ValueKey('collection_add_folder')));
    expect(added, 1);

    await tester.ensureVisible(
      find.byKey(const ValueKey('collection_favorites')),
    );
    await tester.tap(find.byKey(const ValueKey('collection_favorites')));
    await tester.pump();
    expect(changes.last.favoritesOnly, isTrue);

    await tester.enterText(
      find.byKey(const ValueKey('collection_file_types')),
      'png, , HEIC ',
    );
    await tester.pump();
    expect(changes.last.fileTypes, ['png', 'HEIC']);

    await tester.enterText(
      find.byKey(const ValueKey('collection_folder_names')),
      'Screenshots',
    );
    await tester.enterText(
      find.byKey(const ValueKey('collection_name_patterns')),
      'Screenshot*,Screen Shot*',
    );
    await tester.pump();
    expect(changes.last.folderNames, ['Screenshots']);
    expect(changes.last.namePatterns, ['Screenshot*', 'Screen Shot*']);
    expect(changes.last.isEmpty, isFalse);
  });

  testWidgets('picking a day opens the date picker and hands the day back', (
    tester,
  ) async {
    final changes = <CollectionRulesValue>[];
    await pumpAt(
      tester,
      _Host(
        initial: CollectionRulesValue(to: DateTime(2024, 3, 20)),
        changes: changes,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('collection_date_to')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('15'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(changes.last.to, DateTime(2024, 3, 15));
  });

  testWidgets('date picker opens cleanly for out-of-range saved dates', (
    tester,
  ) async {
    for (final saved in [DateTime(1899, 6, 15), DateTime(2099, 6, 15)]) {
      final changes = <CollectionRulesValue>[];
      await pumpAt(
        tester,
        _Host(
          key: ValueKey(saved),
          initial: CollectionRulesValue(from: saved),
          changes: changes,
        ),
      );
      await tester.tap(find.byKey(const ValueKey('collection_date_from')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(changes.last.from, saved);
    }
  });

  testWidgets('ignores a picked day after the form unmounts', (tester) async {
    final changes = <CollectionRulesValue>[];
    final showForm = ValueNotifier<bool>(true);
    addTearDown(showForm.dispose);
    await pumpAt(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: showForm,
        builder: (context, visible, _) => visible
            ? _Host(
                initial: CollectionRulesValue(to: DateTime(2024, 3, 20)),
                changes: changes,
              )
            : const SizedBox.shrink(),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('collection_date_to')));
    await tester.pumpAndSettle();

    showForm.value = false;
    await tester.pump();

    await tester.tap(find.text('15'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
  });

  testWidgets('tag chips choose the account\'s own tags by id', (tester) async {
    final changes = <CollectionRulesValue>[];
    await pumpAt(
      tester,
      _Host(
        initial: const CollectionRulesValue(tagIds: ['1', '9']),
        changes: changes,
        tags: const [
          PhotoTagItem(id: '1', name: 'Garden'),
          PhotoTagItem(id: '2', name: 'Mom'),
          PhotoTagItem(id: '3', name: 'Theirs', ownerName: 'guest'),
        ],
      ),
    );
    expect(find.byKey(const ValueKey('collection_tags')), findsOneWidget);
    expect(find.byKey(const ValueKey('collection_tag_3')), findsNothing);
    final garden = find.byKey(const ValueKey('collection_tag_1'));
    expect(tester.widget<FilterChip>(garden).selected, isTrue);

    await tester.ensureVisible(find.byKey(const ValueKey('collection_tag_2')));
    await tester.tap(find.byKey(const ValueKey('collection_tag_2')));
    await tester.pump();
    expect(changes.last.tagIds, ['1', '9', '2']);

    await tester.tap(garden);
    await tester.pump();
    expect(changes.last.tagIds, ['9', '2']);
    expect(changes.last.isEmpty, isFalse);
  });

  testWidgets('says there are no tags yet when the account has none', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: CollectionRulesForm(
          value: const CollectionRulesValue(),
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.byKey(const ValueKey('collection_tags_empty')), findsOneWidget);
    expect(find.byKey(const ValueKey('collection_tags')), findsNothing);
  });

  testWidgets('the arrival window is a rule of its own', (tester) async {
    final changes = <CollectionRulesValue>[];
    await pumpAt(
      tester,
      _Host(initial: const CollectionRulesValue(), changes: changes),
    );
    final off = find.byKey(const ValueKey('review_window_off'));
    await tester.ensureVisible(off);
    expect(tester.widget<ChoiceChip>(off).selected, isTrue);

    final twoWeeks = find.byKey(const ValueKey('review_window_14'));
    await tester.ensureVisible(twoWeeks);
    await tester.tap(twoWeeks);
    await tester.pump();
    expect(changes.last.reviewDays, 14);
    expect(changes.last.isEmpty, isFalse);

    await tester.tap(off);
    await tester.pump();
    expect(changes.last.reviewDays, isNull);
    expect(changes.last.isEmpty, isTrue);
  });

  test('an arrival window survives the other edits', () {
    final rules = const CollectionRulesValue(
      reviewDays: 30,
    ).copyWith(favoritesOnly: true).withFrom(DateTime(2024)).withTo(null);
    expect(rules.reviewDays, 30);
    expect(rules.withReviewDays(0).reviewDays, 0);
  });

  testWidgets('leaves Add folder out without onAddFolder', (tester) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: CollectionRulesForm(
          value: const CollectionRulesValue(),
          onChanged: (_) {},
        ),
      ),
    );
    expect(find.byKey(const ValueKey('collection_add_folder')), findsNothing);
  });

  test('an empty value has no rule; a range end is a rule', () {
    expect(const CollectionRulesValue().isEmpty, isTrue);
    expect(CollectionRulesValue(from: DateTime(2024)).isEmpty, isFalse);
    expect(const CollectionRulesValue(tagIds: ['1']).isEmpty, isFalse);
    expect(
      const CollectionRulesValue(
        dimensions: CollectionDimensions(aspect: 1),
      ).isEmpty,
      isFalse,
    );
    expect(
      CollectionRulesValue(from: DateTime(2024)).withFrom(null),
      const CollectionRulesValue(),
    );
  });
}
