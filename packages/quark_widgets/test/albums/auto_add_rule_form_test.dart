import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Holds the value the form hands back, as a dialog would, and records it.
class _Host extends StatefulWidget {
  const _Host({required this.initial, required this.changes, this.onAdd});

  final AutoAddRuleValue initial;
  final List<AutoAddRuleValue> changes;
  final VoidCallback? onAdd;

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
}
