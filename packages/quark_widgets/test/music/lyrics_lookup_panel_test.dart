import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _details = LyricsLookupDetails(
  title: 'The Chain',
  artist: 'Fleetwood Mac',
  album: 'Rumours',
  length: Duration(minutes: 4, seconds: 29),
);

const _lines = [
  MusicLyricLine(text: 'Listen to the wind blow'),
  MusicLyricLine(text: ''),
  MusicLyricLine(text: 'Watch the sun rise'),
];

Widget _panel(
  LyricsLookupStage stage, {
  LyricsLookupDetails details = _details,
  List<String>? log,
  List<LyricsLookupDetails>? sent,
  bool canSave = true,
  bool canAdd = false,
  bool isSaving = false,
  String? error,
}) => LyricsLookupPanel(
  stage: stage,
  details: details,
  service: 'LRCLIB',
  host: 'lrclib.net',
  lines: _lines,
  isSaving: isSaving,
  error: error,
  onStart: () => log?.add('start'),
  onSearch: (d) => sent?.add(d),
  onSave: canSave ? () => log?.add('save') : null,
  onCancel: () => log?.add('cancel'),
  onAdd: canAdd ? () => log?.add('add') : null,
);

/// The steps of looking one song's lyrics up online.
void main() {
  testBothViewports('every step fits', (tester, size) async {
    for (final stage in LyricsLookupStage.values) {
      await pumpAt(tester, _panel(stage, error: 'It failed.'), size: size);
      expect(tester.takeException(), isNull, reason: stage.name);
    }
    // In a scrolling parent the panel takes its fallback height.
    await pumpAt(
      tester,
      SingleChildScrollView(child: _panel(LyricsLookupStage.found)),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(LyricsLookupPanel)).height,
      LyricsLookupPanel.defaultHeight,
    );
  });

  testWidgets('the offer sends nothing until asked', (tester) async {
    final log = <String>[];
    final sent = <LyricsLookupDetails>[];
    await pumpAt(tester, _panel(LyricsLookupStage.offer, log: log, sent: sent));

    expect(find.text('No lyrics for this song yet'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_find')));

    expect(log, ['start']);
    expect(sent, isEmpty);
    expect(find.byKey(const ValueKey('lyrics_lookup_add')), findsNothing);
  });

  testBothViewports('the offer lets someone who may add lyrics type them', (
    tester,
    size,
  ) async {
    final log = <String>[];
    await pumpAt(
      tester,
      _panel(LyricsLookupStage.offer, log: log, canAdd: true),
      size: size,
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('add lyrics yourself'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_add')));
    expect(log, ['add']);
  });

  testWidgets('confirming shows what is sent and sends the edited details', (
    tester,
  ) async {
    final log = <String>[];
    final sent = <LyricsLookupDetails>[];
    await pumpAt(
      tester,
      _panel(LyricsLookupStage.confirm, log: log, sent: sent),
    );

    expect(find.textContaining('LRCLIB (lrclib.net)'), findsOneWidget);
    expect(find.textContaining('file name are never sent'), findsOneWidget);
    expect(find.text('The Chain'), findsOneWidget);
    expect(find.text('Fleetwood Mac'), findsOneWidget);
    expect(find.text('Rumours'), findsOneWidget);
    expect(find.text('Length: 4:29'), findsOneWidget);

    await tester.enterText(
      find.byKey(const ValueKey('lyrics_lookup_album')),
      ' Rumours (Deluxe) ',
    );
    await tester.pump();
    await tester.ensureVisible(
      find.byKey(const ValueKey('lyrics_lookup_send')),
    );
    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_send')));

    expect(sent, hasLength(1));
    expect(sent.single.title, 'The Chain');
    expect(sent.single.artist, 'Fleetwood Mac');
    expect(sent.single.album, 'Rumours (Deluxe)');
    expect(sent.single.length, _details.length);

    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_cancel')));
    expect(log, ['cancel']);
  });

  testWidgets('a song with no title or artist cannot be sent', (tester) async {
    final sent = <LyricsLookupDetails>[];
    await pumpAt(
      tester,
      _panel(
        LyricsLookupStage.confirm,
        details: const LyricsLookupDetails(),
        sent: sent,
      ),
    );
    FilledButton send() =>
        tester.widget(find.byKey(const ValueKey('lyrics_lookup_send')));

    expect(send().onPressed, isNull);
    expect(find.textContaining('Length'), findsNothing);

    await tester.enterText(
      find.byKey(const ValueKey('lyrics_lookup_title')),
      'Song',
    );
    await tester.pump();
    expect(send().onPressed, isNull);

    await tester.enterText(
      find.byKey(const ValueKey('lyrics_lookup_artist')),
      'Band',
    );
    await tester.pump();
    expect(send().onPressed, isNotNull);
  });

  testWidgets('a failed search says so on the confirm step', (tester) async {
    await pumpAt(
      tester,
      _panel(LyricsLookupStage.confirm, error: "Couldn't find lyrics."),
    );

    expect(find.byKey(const ValueKey('lyrics_lookup_error')), findsOneWidget);
    expect(find.text("Couldn't find lyrics."), findsOneWidget);
  });

  testWidgets('found lyrics are saved only on Save', (tester) async {
    final log = <String>[];
    await pumpAt(tester, _panel(LyricsLookupStage.found, log: log));

    expect(find.text('Lyrics found on LRCLIB'), findsOneWidget);
    expect(find.text('Listen to the wind blow'), findsOneWidget);
    expect(find.text('♪'), findsOneWidget);
    expect(log, isEmpty);

    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_save')));
    expect(log, ['save']);
    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_cancel')));
    expect(log, ['save', 'cancel']);
  });

  testWidgets('found lyrics in a view-only folder offer no Save', (
    tester,
  ) async {
    await pumpAt(tester, _panel(LyricsLookupStage.found, canSave: false));

    expect(find.byKey(const ValueKey('lyrics_lookup_save')), findsNothing);
    expect(find.textContaining('You can only view this folder'), findsOne);
    expect(find.text('Close'), findsOneWidget);
  });

  testWidgets('saving shows a loader and holds the buttons', (tester) async {
    await pumpAt(tester, _panel(LyricsLookupStage.found, isSaving: true));

    final save = tester.widget<FilledButton>(
      find.byKey(const ValueKey('lyrics_lookup_save')),
    );
    expect(save.onPressed, isNull);
    expect(find.byType(QuarkLoader), findsOneWidget);
  });

  testWidgets('nothing found says so and offers another try', (tester) async {
    final log = <String>[];
    await pumpAt(tester, _panel(LyricsLookupStage.notFound, log: log));

    expect(find.text('No lyrics found'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_retry')));
    await tester.tap(find.byKey(const ValueKey('lyrics_lookup_close')));
    expect(log, ['start', 'cancel']);

    await pumpAt(tester, _panel(LyricsLookupStage.instrumental));
    expect(find.textContaining('music with no words'), findsOneWidget);
  });
}
