import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark/controllers/lyrics_lookup_controller.dart';
import 'package:quark/models/lyrics_lookup.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/widgets/audio_player/audio_lyrics_panel.dart';
import 'package:quark_widgets/quark_widgets.dart';

const _track = MusicTrack(
  relPath: 'Music/chain.mp3',
  title: 'The Chain',
  artist: 'Fleetwood Mac',
  album: 'Rumours',
  durationMs: 269000,
);

const _none = MusicLyrics(source: '', synced: false, lines: [], editable: true);

const _savedLyrics = MusicLyrics(
  source: 'lrc',
  synced: false,
  lines: [(time: Duration.zero, text: 'Listen to the wind blow')],
  editable: true,
);

/// The audio player's lyrics panel with the online lookup beside it.
void main() {
  late int searches;
  late int saves;
  late MusicLyrics onDisk;

  setUp(() {
    searches = 0;
    saves = 0;
    onDisk = _none;
  });

  Future<void> pump(
    WidgetTester tester, {
    required bool enabled,
    LyricsLookupOutcome outcome = LyricsLookupOutcome.found,
  }) async {
    final lyrics = LyricsController(
      fetch: ({required relPath, serial}) async => onDisk,
    );
    final lookup = LyricsLookupController(
      onSaved: lyrics.reload,
      getSettings: () async => LyricsLookupSettings(
        enabled: enabled,
        service: 'LRCLIB',
        host: 'lrclib.net',
      ),
      search:
          ({
            required relPath,
            required title,
            required artist,
            serial = '',
            album = '',
            length = Duration.zero,
          }) async {
            searches++;
            return LyricsLookupResult(
              outcome: outcome,
              lines: outcome == LyricsLookupOutcome.found
                  ? const [
                      (time: Duration.zero, text: 'Listen to the wind blow'),
                    ]
                  : const [],
            );
          },
      save: ({required relPath, serial = ''}) async {
        saves++;
        return onDisk = _savedLyrics;
      },
    );
    addTearDown(lyrics.dispose);
    addTearDown(lookup.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(
          body: AudioLyricsPanel(lyrics: lyrics, lookup: lookup),
        ),
      ),
    );
    await lyrics.load(_track);
    lookup.show(_track);
    await lookup.loadSettings();
    await tester.pumpAndSettle();
  }

  testWidgets('with the lookup off there is no offer', (tester) async {
    await pump(tester, enabled: false);

    expect(find.byType(MusicLyricsView), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics_lookup_find')), findsNothing);
    expect(searches, 0);
  });

  testWidgets('with lyrics on the Quark there is no offer', (tester) async {
    onDisk = _savedLyrics;
    await pump(tester, enabled: true);

    expect(find.byType(MusicLyricsView), findsOneWidget);
    expect(find.byKey(const ValueKey('lyrics_lookup_find')), findsNothing);
  });

  testWidgets('offer, confirm, preview, then Save shows the saved lyrics', (
    tester,
  ) async {
    await pump(tester, enabled: true);

    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_find')));
    await tester.pumpAndSettle();
    expect(searches, 0, reason: 'nothing is sent before the person confirms');
    expect(find.text('The Chain'), findsOneWidget);

    await tester.ensureVisible(
      find.byKey(const ValueKey('lyrics_lookup_send')),
    );
    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_send')));
    await tester.pumpAndSettle();
    expect(searches, 1);
    expect(saves, 0, reason: 'nothing is saved before Save');
    expect(find.text('Lyrics found on LRCLIB'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_save')));
    await tester.pumpAndSettle();
    expect(saves, 1);
    expect(find.byType(MusicLyricsView), findsOneWidget);
    expect(find.text('Listen to the wind blow'), findsOneWidget);
  });

  testWidgets('nothing found says No lyrics found', (tester) async {
    await pump(tester, enabled: true, outcome: LyricsLookupOutcome.notFound);

    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_find')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.byKey(const ValueKey('lyrics_lookup_send')),
    );
    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_send')));
    await tester.pumpAndSettle();

    expect(find.text('No lyrics found'), findsOneWidget);
    expect(saves, 0);
  });
}
