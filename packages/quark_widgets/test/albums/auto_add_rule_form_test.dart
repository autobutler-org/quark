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
    this.availableTags = const [],
  });

  final AutoAddRuleValue initial;
  final List<AutoAddRuleValue> changes;
  final VoidCallback? onAdd;
  final List<String> availableTags;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late AutoAddRuleValue _value = widget.initial;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    child: AutoAddRuleForm(
      value: _value,
      onAddFolder: widget.onAdd,
      availableTags: widget.availableTags,
      onChanged: (next) {
        widget.changes.add(next);
        setState(() => _value = next);
      },
    ),
  );
}

const _folder = CollectionFolder(
  serial: '',
  path: 'DCIM/Garden',
  label: 'DCIM/Garden',
  driveName: 'Internal storage',
);

void main() {
  testBothViewports('lays the rule out without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: AutoAddRuleForm(
          value: AutoAddRuleValue(
            from: DateTime(2024, 7, 1),
            folders: const [_folder],
          ),
          onChanged: (_) {},
          onAddFolder: () {},
          availableTags: const ['Garden', 'Summer', 'A rather long tag name'],
          error: 'Choose a date or a folder.',
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('DCIM/Garden'), findsOneWidget);
    expect(find.text('Internal storage'), findsOneWidget);
    expect(find.text('Choose a date or a folder.'), findsOneWidget);
    expect(find.byKey(const ValueKey('auto_add_from_clear')), findsOneWidget);
    expect(find.byKey(const ValueKey('auto_add_to_clear')), findsNothing);
  });

  testWidgets('says any folder when none is chosen', (tester) async {
    await pumpAt(
      tester,
      AutoAddRuleForm(value: const AutoAddRuleValue(), onChanged: (_) {}),
    );
    expect(find.text('Any folder you can open.'), findsOneWidget);
    expect(find.text('You have no tags yet.'), findsOneWidget);
    expect(find.byKey(const ValueKey('auto_add_add_folder')), findsNothing);
  });

  testWidgets('every control hands back the rule it changed', (tester) async {
    final changes = <AutoAddRuleValue>[];
    var added = 0;
    await pumpAt(
      tester,
      _Host(
        initial: AutoAddRuleValue(
          from: DateTime(2024, 1, 1),
          folders: const [_folder],
        ),
        changes: changes,
        onAdd: () => added++,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('auto_add_from_clear')));
    await tester.pump();
    expect(changes.last.from, isNull);
    expect(changes.last.isEmpty, isFalse);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('auto_add_folder_0')),
        matching: find.byTooltip('Remove'),
      ),
    );
    await tester.pump();
    expect(changes.last.folders, isEmpty);
    expect(changes.last.isEmpty, isTrue);

    await tester.tap(find.byKey(const ValueKey('auto_add_add_folder')));
    expect(added, 1);

    await tester.ensureVisible(find.byKey(const ValueKey('auto_add_paused')));
    await tester.tap(find.byKey(const ValueKey('auto_add_paused')));
    await tester.pump();
    expect(changes.last.paused, isTrue);
  });

  testWidgets('picking a tag names it, ignoring case, and a tag the caller no '
      'longer lists still shows so it can be taken off', (tester) async {
    final changes = <AutoAddRuleValue>[];
    await pumpAt(
      tester,
      _Host(
        initial: const AutoAddRuleValue(tags: ['garden', 'Old']),
        changes: changes,
        availableTags: const ['Garden', 'Summer'],
      ),
    );
    expect(find.byKey(const ValueKey('auto_add_tag_Old')), findsOneWidget);
    FilterChip chip(String name) =>
        tester.widget<FilterChip>(find.byKey(ValueKey('auto_add_tag_$name')));
    expect(chip('Garden').selected, isTrue);
    expect(chip('Summer').selected, isFalse);

    await tester.ensureVisible(
      find.byKey(const ValueKey('auto_add_tag_Summer')),
    );
    await tester.tap(find.byKey(const ValueKey('auto_add_tag_Summer')));
    await tester.pump();
    expect(changes.last.tags, ['garden', 'Old', 'Summer']);

    await tester.tap(find.byKey(const ValueKey('auto_add_tag_Garden')));
    await tester.pump();
    expect(changes.last.tags, ['Old', 'Summer']);
    expect(changes.last.isEmpty, isFalse);
  });

  testWidgets(
    'shows tagsError in error color instead of empty copy, while keeping '
    'already-picked tags removable',
    (tester) async {
      final changes = <AutoAddRuleValue>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: AutoAddRuleForm(
            value: const AutoAddRuleValue(tags: ['Garden']),
            tagsError: "Couldn't load your tags.",
            onChanged: changes.add,
          ),
        ),
      );
      final errorFinder = find.text("Couldn't load your tags.");
      expect(errorFinder, findsOneWidget);
      expect(find.text('You have no tags yet.'), findsNothing);
      final context = tester.element(errorFinder);
      expect(
        tester.widget<Text>(errorFinder).style?.color,
        QuarkTokens.of(context).error,
      );

      final chipFinder = find.byKey(const ValueKey('auto_add_tag_Garden'));
      expect(chipFinder, findsOneWidget);
      expect(tester.widget<FilterChip>(chipFinder).selected, isTrue);

      await tester.ensureVisible(chipFinder);
      await tester.tap(chipFinder);
      await tester.pump();
      expect(changes.last.tags, isEmpty);
    },
  );

  testWidgets('shows tagsError without chips when no tags are picked', (
    tester,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: AutoAddRuleForm(
          value: const AutoAddRuleValue(),
          tagsError: "Couldn't load your tags.",
          onChanged: (_) {},
        ),
      ),
    );
    final errorFinder = find.text("Couldn't load your tags.");
    expect(errorFinder, findsOneWidget);
    expect(find.text('You have no tags yet.'), findsNothing);
    final context = tester.element(errorFinder);
    expect(
      tester.widget<Text>(errorFinder).style?.color,
      QuarkTokens.of(context).error,
    );
  });
}
