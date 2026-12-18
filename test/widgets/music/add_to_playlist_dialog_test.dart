import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/music_playlist.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/music/add_to_playlist_dialog.dart';
import 'package:quark_widgets/quark_widgets.dart';

void main() {
  const track = MusicTrack(
    relPath: 'shared/a.flac',
    title: 'So What',
    artist: 'Miles Davis',
  );

  testWidgets('adds a track to an existing playlist and shows snackbar', (
    tester,
  ) async {
    final appended = <(String, List<MusicPlaylistTrackRef>)>[];

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAddTrackToPlaylist(
                context,
                track,
                listPlaylists: () async => const [
                  MusicPlaylistSummary(name: 'Road Trip', trackCount: 2),
                ],
                addTracks: (name, tracks) async {
                  appended.add((name, tracks));
                  return MusicPlaylist(name: name, trackCount: 3);
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.text('Road Trip'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('music_add_to_playlist_item_Road Trip')),
    );
    await tester.pumpAndSettle();

    expect(appended, hasLength(1));
    expect(appended.single.$1, 'Road Trip');
    expect(appended.single.$2.single.relPath, 'shared/a.flac');
    expect(find.text('Added So What to Road Trip'), findsOneWidget);
  });

  testWidgets('creates a new playlist from the dialog and surfaces 409 error', (
    tester,
  ) async {
    var attempts = 0;

    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => showAddTrackToPlaylist(
                context,
                track,
                listPlaylists: () async => const [],
                createPlaylist: (name, {tracks}) async {
                  attempts++;
                  if (attempts == 1) {
                    throw const ApiException(409, 'duplicate');
                  }
                  return MusicPlaylist(name: name, trackCount: 1);
                },
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('music_add_to_playlist_new')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('music_playlist_name_input')),
      'Taken',
    );
    await tester.tap(find.byKey(const ValueKey('music_playlist_name_submit')));
    await tester.pumpAndSettle();

    expect(find.text(Errors.playlistNameTaken), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music_add_to_playlist_new')));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('music_playlist_name_input')),
      'Fresh Mix',
    );
    await tester.tap(find.byKey(const ValueKey('music_playlist_name_submit')));
    await tester.pumpAndSettle();

    expect(find.text('Added So What to Fresh Mix'), findsOneWidget);
  });
}
