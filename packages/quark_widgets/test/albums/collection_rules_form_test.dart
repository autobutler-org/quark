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
    super.key,
  });

  final CollectionRulesValue initial;
  final List<CollectionRulesValue> changes;
  final VoidCallback? onAdd;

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
          ),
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
    expect(
      CollectionRulesValue(from: DateTime(2024)).withFrom(null),
      const CollectionRulesValue(),
    );
  });
}
