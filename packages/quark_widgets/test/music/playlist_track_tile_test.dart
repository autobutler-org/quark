import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A playlist track row: normal and missing states, drag handle, and remove.
void main() {
  const track = MusicTrackItem(
    path: 'shared/mixed/1.flac',
    title: 'So What',
    artist: 'Miles Davis',
    album: 'Kind of Blue',
    duration: Duration(minutes: 9, seconds: 22),
  );

  testBothViewports('renders available track with tap and remove callbacks', (
    tester,
    size,
  ) async {
    final tapped = <MusicTrackItem>[];
    var removed = 0;

    await pumpAt(
      tester,
      ReorderableListView(
        buildDefaultDragHandles: false,
        onReorderItem: (_, _) {},
        children: [
          PlaylistTrackTile(
            key: const ValueKey('item_0'),
            item: track,
            index: 0,
            onTap: tapped.add,
            onRemove: () => removed++,
          ),
        ],
      ),
      size: size,
    );

    expect(find.text('So What'), findsOneWidget);
    expect(find.text('Miles Davis · Kind of Blue'), findsOneWidget);
    expect(find.text('9:22'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music_playlist_track_drag_0')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('music_playlist_track_0')));
    await tester.pump();
    expect(tapped, [same(track)]);

    await tester.tap(
      find.byKey(const ValueKey('music_playlist_track_remove_0')),
    );
    await tester.pump();
    expect(removed, 1);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('greys out missing track, blocks tap, keeps remove', (
    tester,
    size,
  ) async {
    var tapped = 0;
    var removed = 0;

    await pumpAt(
      tester,
      ReorderableListView(
        buildDefaultDragHandles: false,
        onReorderItem: (_, _) {},
        children: [
          PlaylistTrackTile(
            key: const ValueKey('item_0'),
            item: const MusicTrackItem(
              path: 'deleted/gone.flac',
              title: 'Deleted Song',
              duration: Duration(minutes: 3, seconds: 5),
            ),
            index: 0,
            missing: true,
            onTap: (_) => tapped++,
            onRemove: () => removed++,
          ),
        ],
      ),
      size: size,
    );

    expect(find.text('Deleted Song'), findsOneWidget);
    expect(find.text('Missing file'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music_playlist_track_0')));
    await tester.pump();
    expect(tapped, 0);

    await tester.tap(
      find.byKey(const ValueKey('music_playlist_track_remove_0')),
    );
    await tester.pump();
    expect(removed, 1);
    expect(tester.takeException(), isNull);
  });
}
