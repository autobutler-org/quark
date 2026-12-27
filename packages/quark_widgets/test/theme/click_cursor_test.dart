import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/cursor.dart';
import '../support/pump.dart';

/// A shared control, built enabled or disabled.
typedef ControlBuilder = Widget Function({required bool enabled});

/// #5717: Material shows the pointing hand over its buttons on the web only, so
/// the desktop apps kept the arrow over Done in Docs and most other controls.
void main() {
  const key = ValueKey('control');
  void tap() {}

  final controls = <String, ControlBuilder>{
    'QuarkBarChip': ({required enabled}) => QuarkBarChip(
      key: key,
      label: 'Done',
      icon: QuarkIcons.check,
      onPressed: enabled ? tap : null,
    ),
    'QuarkBarIconButton': ({required enabled}) => QuarkBarIconButton(
      key: key,
      icon: QuarkIcons.check,
      tooltip: 'Select',
      onPressed: enabled ? tap : null,
    ),
    'FilledButton': ({required enabled}) => FilledButton(
      key: key,
      onPressed: enabled ? tap : null,
      child: const Text('Save'),
    ),
    'FilledButton with its own style': ({required enabled}) => FilledButton(
      key: key,
      style: FilledButton.styleFrom(backgroundColor: Colors.red),
      onPressed: enabled ? tap : null,
      child: const Text('Delete'),
    ),
    'OutlinedButton': ({required enabled}) => OutlinedButton(
      key: key,
      onPressed: enabled ? tap : null,
      child: const Text('Save'),
    ),
    'TextButton': ({required enabled}) => TextButton(
      key: key,
      onPressed: enabled ? tap : null,
      child: const Text('Save'),
    ),
    'ElevatedButton': ({required enabled}) => ElevatedButton(
      key: key,
      onPressed: enabled ? tap : null,
      child: const Text('Save'),
    ),
    'IconButton': ({required enabled}) => IconButton(
      key: key,
      onPressed: enabled ? tap : null,
      icon: const Icon(QuarkIcons.check),
    ),
    'FloatingActionButton': ({required enabled}) => FloatingActionButton(
      key: key,
      onPressed: enabled ? tap : null,
      child: const Icon(QuarkIcons.check),
    ),
    'MenuItemButton': ({required enabled}) => MenuItemButton(
      key: key,
      onPressed: enabled ? tap : null,
      child: const Text('Rename'),
    ),
    'PopupMenuButton': ({required enabled}) => PopupMenuButton<int>(
      key: key,
      enabled: enabled,
      itemBuilder: (_) => const [],
    ),
    'Checkbox': ({required enabled}) =>
        Checkbox(key: key, value: true, onChanged: enabled ? (_) {} : null),
    'Radio': ({required enabled}) => RadioGroup<int>(
      groupValue: 1,
      onChanged: (_) {},
      child: Radio<int>(key: key, value: 1, enabled: enabled),
    ),
    'Switch': ({required enabled}) =>
        Switch(key: key, value: true, onChanged: enabled ? (_) {} : null),
    'ListTile': ({required enabled}) => ListTile(
      key: key,
      title: const Text('Photos'),
      enabled: enabled,
      onTap: tap,
    ),
    'QuarkSegmentedChoice': ({required enabled}) => QuarkSegmentedChoice<int>(
      segments: [
        const ButtonSegment(value: 1, label: Text('One')),
        ButtonSegment(
          value: 2,
          label: const Text('Two', key: key),
          enabled: enabled,
        ),
      ],
      selected: 1,
      onChanged: (_) {},
    ),
    'QuarkDropdownField': ({required enabled}) => QuarkDropdownField<int>(
      key: key,
      labelText: 'Folder',
      initialValue: 1,
      items: const [DropdownMenuItem(value: 1, child: Text('One'))],
      onChanged: enabled ? (_) {} : null,
    ),
    'QuarkTappable': ({required enabled}) => QuarkTappable(
      key: key,
      onTap: enabled ? tap : null,
      child: const SizedBox.square(dimension: 48),
    ),
  };

  final desktop = TargetPlatformVariant.desktop();
  for (final MapEntry(key: name, value: build) in controls.entries) {
    testWidgets('$name shows the hand while it is enabled', (tester) async {
      await pumpAt(tester, Center(child: build(enabled: true)));
      expect(
        await cursorOver(tester, find.byKey(key)),
        SystemMouseCursors.click,
      );
    }, variant: desktop);

    testWidgets('$name does not show the hand while it is disabled', (
      tester,
    ) async {
      await pumpAt(tester, Center(child: build(enabled: false)));
      expect(
        await cursorOver(tester, find.byKey(key)),
        isNot(SystemMouseCursors.click),
      );
    }, variant: desktop);
  }

  testWidgets('a popup menu row shows the hand unless it is disabled', (
    tester,
  ) async {
    await pumpAt(
      tester,
      Center(
        child: PopupMenuButton<int>(
          key: key,
          itemBuilder: (_) => const [
            PopupMenuItem(child: Text('Rename')),
            PopupMenuItem(enabled: false, child: Text('Delete')),
          ],
        ),
      ),
    );
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    expect(
      await cursorOver(tester, find.text('Rename')),
      SystemMouseCursors.click,
    );
    expect(
      await cursorOver(tester, find.text('Delete')),
      isNot(SystemMouseCursors.click),
    );
  }, variant: desktop);

  testWidgets('a tappable over selectable text shows the hand', (tester) async {
    await pumpAt(
      tester,
      SelectionArea(
        child: Center(
          child: QuarkTappable(onTap: tap, child: const Text('Report.pdf')),
        ),
      ),
    );
    expect(
      await cursorOver(tester, find.text('Report.pdf')),
      SystemMouseCursors.click,
    );
  }, variant: desktop);

  testWidgets('a dropdown row shows the hand', (tester) async {
    await pumpAt(
      tester,
      Center(child: controls['QuarkDropdownField']!(enabled: true)),
    );
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
    expect(
      await cursorOver(tester, find.text('One').last),
      SystemMouseCursors.click,
    );
  }, variant: desktop);

  testWidgets("a chip's remove button shows the hand", (tester) async {
    await pumpAt(
      tester,
      Center(
        child: PhotoTagChip(
          tag: const PhotoTagItem(id: '1', name: 'Beach'),
          onRemove: tap,
        ),
      ),
    );
    expect(
      await cursorOver(
        tester,
        find.byKey(const ValueKey('photo_tag_chip_remove_1')),
      ),
      SystemMouseCursors.click,
    );
  }, variant: desktop);

  testWidgets('a text field keeps the text cursor', (tester) async {
    await pumpAt(tester, const Center(child: TextField(key: key)));
    expect(await cursorOver(tester, find.byKey(key)), SystemMouseCursors.text);
  }, variant: desktop);
}
