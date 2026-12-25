import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/controllers/lyrics_controller.dart';
import 'package:quark/models/music_lyrics.dart';
import 'package:quark/models/music_track.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/audio_player/audio_lyrics_panel.dart';
import 'package:quark_widgets/quark_widgets.dart';

const _track = MusicTrack(relPath: 'Music/chain.mp3', title: 'The Chain');

MusicLyrics _lyrics({
  String source = '',
  bool synced = false,
  bool editable = true,
  List<({Duration time, String text})> lines = const [],
}) => MusicLyrics(
  source: source,
  synced: synced,
  lines: lines,
  editable: editable,
);

/// The audio player's lyrics panel with the lyrics editor (#5445): adding
/// lyrics to a song with none, fixing the ones shown, removing them, and
/// offering none of it in a folder the person can only view.
void main() {
  const add = ValueKey('music_lyrics_add');
  const edit = ValueKey('music_lyrics_edit');
  const field = ValueKey('music_lyrics_editor_text');
  const save = ValueKey('music_lyrics_editor_save');
  const dialog = ValueKey('music_lyrics_editor_dialog');

  late MusicLyrics onDisk;
  late List<String> saved;
  late int removes;
  Object? failure;

  setUp(() {
    onDisk = _lyrics();
    saved = [];
    removes = 0;
    failure = null;
  });

  Future<void> pump(WidgetTester tester) async {
    final lyrics = LyricsController(
      fetch: ({required relPath, serial}) async => onDisk,
      save: ({required relPath, required text, serial}) async {
        if (failure case final Object e) throw e;
        saved.add(text);
        return onDisk = _lyrics(
          source: 'lrc',
          lines: [
            for (final line in text.split('\n'))
              (time: Duration.zero, text: line),
          ],
        );
      },
      remove: ({required relPath, serial}) async {
        removes++;
        onDisk = _lyrics();
      },
    );
    addTearDown(lyrics.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.from(QuarkTokens.dark, Brightness.dark),
        home: Scaffold(body: AudioLyricsPanel(lyrics: lyrics)),
      ),
    );
    await lyrics.load(_track);
    await tester.pumpAndSettle();
  }

  testWidgets('a view-only folder offers no way to add or edit', (
    tester,
  ) async {
    onDisk = _lyrics(editable: false);
    await pump(tester);
    expect(find.byKey(add), findsNothing);
    expect(find.text('No lyrics are saved with this song.'), findsOneWidget);

    onDisk = _lyrics(
      source: 'lrc',
      editable: false,
      lines: [(time: Duration.zero, text: 'Listen to the wind blow')],
    );
    await pump(tester);
    expect(find.text('Listen to the wind blow'), findsOneWidget);
    expect(find.byKey(edit), findsNothing);
  });

  testWidgets('Add lyrics opens the editor, and Save shows the lyrics', (
    tester,
  ) async {
    await pump(tester);

    await tester.tap(find.byKey(add));
    await tester.pumpAndSettle();
    expect(find.text('Add lyrics'), findsWidgets);
    expect(find.text('The Chain'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('music_lyrics_editor_remove')),
      findsNothing,
    );

    await tester.enterText(find.byKey(field), 'Listen to the wind blow');
    await tester.pump();
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();

    expect(saved, ['Listen to the wind blow']);
    expect(find.byKey(dialog), findsNothing);
    expect(find.text('Listen to the wind blow'), findsOneWidget);
    expect(find.byKey(edit), findsOneWidget);
  });

  testWidgets('editing timed lyrics starts from the lines with their times', (
    tester,
  ) async {
    onDisk = _lyrics(
      source: 'embedded',
      synced: true,
      lines: [(time: const Duration(milliseconds: 1500), text: 'Hello the')],
    );
    await pump(tester);

    await tester.tap(find.byKey(edit));
    await tester.pumpAndSettle();
    expect(find.text('Edit lyrics'), findsOneWidget);
    expect(find.text('[00:01.50]Hello the'), findsOneWidget);
    expect(find.textContaining('times in brackets'), findsOneWidget);
    // Lyrics inside the song file are not a lyrics file to remove.
    expect(
      find.byKey(const ValueKey('music_lyrics_editor_remove')),
      findsNothing,
    );

    await tester.enterText(find.byKey(field), '[00:01.50]Hello there');
    await tester.pump();
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();

    expect(saved, ['[00:01.50]Hello there']);
    expect(find.byKey(dialog), findsNothing);
  });

  testWidgets('a failed save stays open with a sentence', (tester) async {
    failure = ApiException(413, 'save lyrics');
    await pump(tester);

    await tester.tap(find.byKey(add));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(field), 'Too much');
    await tester.pump();
    await tester.tap(find.byKey(save));
    await tester.pumpAndSettle();

    expect(find.byKey(dialog), findsOneWidget);
    expect(find.text(Errors.lyricsTooLong), findsOneWidget);

    // Opening the editor again starts without the old failure.
    await tester.tap(find.byKey(const ValueKey('music_lyrics_editor_cancel')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(add));
    await tester.pumpAndSettle();
    expect(find.text(Errors.lyricsTooLong), findsNothing);
  });

  testWidgets('Remove lyrics asks first, then removes the lyrics file', (
    tester,
  ) async {
    onDisk = _lyrics(
      source: 'lrc',
      lines: [(time: Duration.zero, text: 'Listen to the wind blow')],
    );
    await pump(tester);

    await tester.tap(find.byKey(edit));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music_lyrics_editor_remove')));
    await tester.pumpAndSettle();
    expect(find.text('Remove lyrics from this song?'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music_lyrics_remove_cancel')));
    await tester.pumpAndSettle();
    expect(removes, 0);
    expect(find.byKey(dialog), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('music_lyrics_editor_remove')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('music_lyrics_remove_confirm')));
    await tester.pumpAndSettle();

    expect(removes, 1);
    expect(find.byKey(dialog), findsNothing);
    expect(find.text('No lyrics for this song yet'), findsOneWidget);
  });
}
