import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Smart playlist header: plain summary, song count, and all action buttons.
void main() {
  testBothViewports('renders summary and triggers all actions', (
    tester,
    size,
  ) async {
    var played = 0;
    var edited = 0;
    var snapshotted = 0;
    var exported = 0;
    var renamed = 0;
    var deleted = 0;

    await pumpAt(
      tester,
      SmartPlaylistHeader(
        ruleSummary: 'Matches all rules: Genre is Jazz · Rated 4+ stars',
        totalCount: 28,
        onPlay: () => played++,
        onEditRules: () => edited++,
        onSaveSnapshot: () => snapshotted++,
        onExport: () => exported++,
        onRename: () => renamed++,
        onDelete: () => deleted++,
      ),
      size: size,
    );

    expect(find.text('Auto-updated · 28 songs'), findsOneWidget);
    expect(
      find.text('Matches all rules: Genre is Jazz · Rated 4+ stars'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('smart_playlist_play')));
    await tester.tap(find.byKey(const ValueKey('smart_playlist_edit')));
    await tester.tap(find.byKey(const ValueKey('smart_playlist_snapshot')));
    await tester.tap(find.byKey(const ValueKey('smart_playlist_export')));
    await tester.tap(find.byKey(const ValueKey('smart_playlist_rename')));
    await tester.tap(find.byKey(const ValueKey('smart_playlist_delete')));
    await tester.pump();

    expect(
      [played, edited, snapshotted, exported, renamed, deleted],
      [1, 1, 1, 1, 1, 1],
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('disables actions when disabled is true', (
    tester,
    size,
  ) async {
    var edited = 0;
    await pumpAt(
      tester,
      SmartPlaylistHeader(
        ruleSummary: 'Played in the last 30 days',
        totalCount: 1,
        disabled: true,
        onEditRules: () => edited++,
        onRename: () {},
        onDelete: () {},
      ),
      size: size,
    );

    expect(find.text('Auto-updated · 1 song'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('smart_playlist_edit')));
    await tester.pump();
    expect(edited, 0);
    expect(tester.takeException(), isNull);
  });
}
