import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A playlist row: name, track/missing counts, duration, and rename/delete menu.
void main() {
  testBothViewports('renders playlist details and reports tap and menu', (
    tester,
    size,
  ) async {
    final tapped = <String>[];
    final exported = <String>[];
    final renamed = <String>[];
    final deleted = <String>[];

    await pumpAt(
      tester,
      PlaylistListTile(
        name: 'Road Trip',
        trackCount: 12,
        missingCount: 2,
        duration: const Duration(minutes: 42, seconds: 5),
        coverBuilder: (_) => const Text('cover'),
        onTap: tapped.add,
        onExport: exported.add,
        onRename: renamed.add,
        onDelete: deleted.add,
      ),
      size: size,
    );

    expect(find.text('Road Trip'), findsOneWidget);
    expect(find.text('12 tracks · 42:05 · 2 missing'), findsOneWidget);
    expect(find.text('cover'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music_playlist_Road Trip')));
    await tester.pump();
    expect(tapped, ['Road Trip']);

    await tester.tap(
      find.byKey(const ValueKey('music_playlist_menu_Road Trip')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music_playlist_export_Road Trip')),
    );
    await tester.pumpAndSettle();
    expect(exported, ['Road Trip']);

    await tester.tap(
      find.byKey(const ValueKey('music_playlist_menu_Road Trip')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music_playlist_rename_Road Trip')),
    );
    await tester.pumpAndSettle();
    expect(renamed, ['Road Trip']);

    await tester.tap(
      find.byKey(const ValueKey('music_playlist_menu_Road Trip')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('music_playlist_delete_Road Trip')),
    );
    await tester.pumpAndSettle();
    expect(deleted, ['Road Trip']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('survives a long playlist name without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      PlaylistListTile(
        name: 'A very long playlist title ' * 12,
        trackCount: 1,
        onTap: (_) {},
        onRename: (_) {},
        onDelete: (_) {},
      ),
      size: size,
    );

    expect(find.text('1 track'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('renders smart playlist summary and edit rules action', (
    tester,
    size,
  ) async {
    final edited = <String>[];

    await pumpAt(
      tester,
      PlaylistListTile(
        name: 'Played in the last month',
        trackCount: 0,
        isSmart: true,
        ruleSummary: 'Played in the last 30 days',
        onTap: (_) {},
        onEditRules: edited.add,
        onExport: (_) {},
        onRename: (_) {},
        onDelete: (_) {},
      ),
      size: size,
    );

    expect(
      find.text('Auto-updated · Played in the last 30 days'),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(
        const ValueKey('music_playlist_menu_Played in the last month'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        const ValueKey('music_playlist_edit_rules_Played in the last month'),
      ),
    );
    await tester.pumpAndSettle();
    expect(edited, ['Played in the last month']);
    expect(tester.takeException(), isNull);
  });
}
