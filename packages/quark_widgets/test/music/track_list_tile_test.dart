import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// A song row, guarding long metadata, duration formatting, and its path key.
void main() {
  const track = MusicTrackItem(
    path: 'Miles Davis/Kind of Blue/01 So What.flac',
    title: 'So What',
    artist: 'Miles Davis',
    album: 'Kind of Blue',
    duration: Duration(minutes: 9, seconds: 22),
  );

  testBothViewports('renders metadata and reports the tapped track', (
    tester,
    size,
  ) async {
    final tapped = <MusicTrackItem>[];
    await pumpAt(
      tester,
      TrackListTile(
        item: track,
        coverBuilder: (context) => const Text('cover'),
        onTap: tapped.add,
      ),
      size: size,
    );

    expect(find.text('So What'), findsOneWidget);
    expect(find.text('Miles Davis · Kind of Blue'), findsOneWidget);
    expect(find.text('9:22'), findsOneWidget);
    expect(find.text('cover'), findsOneWidget);
    await tester.tap(
      find.byKey(
        const ValueKey('music_track_Miles Davis/Kind of Blue/01 So What.flac'),
      ),
    );
    await tester.pump();

    expect(tapped, [same(track)]);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('survives long metadata without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      TrackListTile(
        item: MusicTrackItem(
          path: 'long.flac',
          title: 'A title that keeps going ' * 20,
          artist: 'An artist with an exceptionally long stage name ' * 10,
          album: 'An album with a deluxe anniversary subtitle ' * 10,
          duration: Duration(hours: 1, minutes: 2, seconds: 3),
        ),
        onTap: (_) {},
      ),
      size: size,
    );

    expect(find.text('1:02:03'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('offers play next and add to queue from its menu', (
    tester,
    size,
  ) async {
    final next = <MusicTrackItem>[];
    final queued = <MusicTrackItem>[];
    await pumpAt(
      tester,
      TrackListTile(
        item: MusicTrackItem(
          path: track.path,
          title: 'A title that keeps going ' * 20,
          artist: track.artist,
          duration: track.duration,
        ),
        onPlayNext: next.add,
        onAddToQueue: queued.add,
      ),
      size: size,
    );
    expect(find.text('9:22'), findsOneWidget);
    expect(tester.takeException(), isNull);

    final menu = find.byKey(ValueKey('music_track_menu_${track.path}'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('music_track_play_next_${track.path}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('music_track_add_to_queue_${track.path}')),
    );
    await tester.pumpAndSettle();

    expect(next.single.path, track.path);
    expect(queued.single.path, track.path);
  });

  testWidgets('leaves out a menu row whose callback is null', (tester) async {
    await pumpAt(tester, TrackListTile(item: track, onAddToQueue: (_) {}));

    await tester.tap(find.byKey(ValueKey('music_track_menu_${track.path}')));
    await tester.pumpAndSettle();

    expect(find.text('Add to queue'), findsOneWidget);
    expect(find.text('Play next'), findsNothing);
  });

  testWidgets('offers add to playlist when callback is set', (tester) async {
    final added = <MusicTrackItem>[];
    await pumpAt(
      tester,
      TrackListTile(item: track, onAddToPlaylist: added.add),
    );

    await tester.tap(find.byKey(ValueKey('music_track_menu_${track.path}')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(ValueKey('music_track_add_to_playlist_${track.path}')),
    );
    await tester.pumpAndSettle();

    expect(added.single.path, track.path);
  });

  testWidgets('has no menu without queue callbacks', (tester) async {
    await pumpAt(tester, TrackListTile(item: track, onTap: (_) {}));

    expect(find.byTooltip('More options'), findsNothing);
  });

  testWidgets('uses the path in its documented key', (tester) async {
    await pumpAt(tester, TrackListTile(item: track, onTap: (_) {}));

    expect(
      find.byKey(
        const ValueKey('music_track_Miles Davis/Kind of Blue/01 So What.flac'),
      ),
      findsOneWidget,
    );
  });

  for (final brightness in [Brightness.dark, Brightness.light]) {
    testWidgets('$brightness: metadata follows the active token set', (
      tester,
    ) async {
      await pumpAt(
        tester,
        TrackListTile(item: track, onTap: (_) {}),
        brightness: brightness,
      );
      final tokens = brightness == Brightness.dark
          ? QuarkTokens.dark
          : QuarkTokens.light;

      expect(
        tester.widget<Text>(find.text('9:22')).style?.color,
        tokens.mutedForeground,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'offers Edit info on long-press and disables with tooltip when unsupported',
    (tester) async {
      final edited = <MusicTrackItem>[];
      await pumpAt(tester, TrackListTile(item: track, onEditInfo: edited.add));

      await tester.longPress(find.byKey(ValueKey('music_track_${track.path}')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(ValueKey('music_track_edit_info_${track.path}')),
      );
      await tester.pumpAndSettle();
      expect(edited, [same(track)]);

      await pumpAt(
        tester,
        const TrackListTile(
          item: track,
          editInfoDisabledReason: 'Tag editing is not supported for WAV files',
        ),
      );
      await tester.tap(find.byKey(ValueKey('music_track_menu_${track.path}')));
      await tester.pumpAndSettle();
      final item = tester.widget<PopupMenuItem<int>>(
        find.byKey(ValueKey('music_track_edit_info_${track.path}')),
      );
      expect(item.enabled, isFalse);
      expect(
        find.byTooltip('Tag editing is not supported for WAV files'),
        findsOneWidget,
      );
    },
  );
}
