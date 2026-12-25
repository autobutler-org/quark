// cspell:ignore Karajan Berliner Philharmoniker moto Frédéric Mutter Mahler
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  testBothViewports('ClassicalComposerTile renders counts and reports tap', (
    tester,
    size,
  ) async {
    final tapped = <String>[];
    await pumpAt(
      tester,
      ClassicalComposerTile(
        item: const ClassicalComposerItem(
          name: 'Ludwig van Beethoven',
          workCount: 9,
          trackCount: 36,
        ),
        onTap: tapped.add,
      ),
      size: size,
    );

    expect(find.text('Ludwig van Beethoven'), findsOneWidget);
    expect(find.text('9 works · 36 tracks'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('classical_composer_Ludwig van Beethoven')),
    );
    await tester.pump();
    expect(tapped, ['Ludwig van Beethoven']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'ClassicalComposerTile omits zero works when only tracks are tagged',
    (tester, size) async {
      await pumpAt(
        tester,
        ClassicalComposerTile(
          item: const ClassicalComposerItem(
            name: 'Frédéric Chopin',
            workCount: 0,
            trackCount: 3,
          ),
          onTap: (_) {},
        ),
        size: size,
      );

      expect(find.text('3 tracks'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('ClassicalWorkTile shows composer and recording count', (
    tester,
    size,
  ) async {
    final tapped = <String>[];
    await pumpAt(
      tester,
      ClassicalWorkTile(
        item: const ClassicalWorkItem(
          workKey: 'mb:sym5',
          title: 'Symphony No. 5 in C minor, Op. 67',
          composer: 'Ludwig van Beethoven',
          catalogNo: 'Op. 67',
          recordingCount: 3,
          trackCount: 12,
        ),
        onTap: tapped.add,
      ),
      size: size,
    );

    expect(find.text('Symphony No. 5 in C minor, Op. 67'), findsOneWidget);
    expect(find.text('Ludwig van Beethoven · 3 recordings'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('classical_work_mb:sym5')));
    await tester.pump();
    expect(tapped, ['mb:sym5']);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'ClassicalBreadcrumb wraps cleanly and triggers ancestor callbacks',
    (tester, size) async {
      final selected = <int>[];
      await pumpAt(
        tester,
        ClassicalBreadcrumb(
          segments: const [
            'Composers',
            'Ludwig van Beethoven',
            'Symphony No. 5 in C minor, Op. 67',
          ],
          onSelect: selected.add,
        ),
        size: size,
      );

      await tester.tap(find.byKey(const ValueKey('classical_breadcrumb_0')));
      await tester.tap(find.byKey(const ValueKey('classical_breadcrumb_1')));
      await tester.pump();
      expect(selected, [0, 1]);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'ClassicalRecordingCard plays whole work, taps movement, and collapses long lists',
    (tester, size) async {
      var playedWork = 0;
      final tappedMovements = <String>[];
      var toggledExpand = 0;
      final movements = [
        for (var i = 1; i <= 10; i++)
          ClassicalMovementItem(
            path: 'opera/$i.flac',
            title: 'Scene $i',
            movementName: 'Scene $i',
            movementNo: i,
            duration: const Duration(minutes: 4, seconds: 5),
          ),
      ];

      await pumpAt(
        tester,
        SingleChildScrollView(
          child: ClassicalRecordingCard(
            recording: ClassicalRecordingItem(
              recordingKey: 'rec-1',
              albumKey: 'alb-1',
              albumTitle: 'Complete Recording',
              year: 1963,
              conductor: 'Herbert von Karajan',
              ensemble: 'Berliner Philharmoniker',
              duration: const Duration(minutes: 41),
              movements: movements,
            ),
            expanded: false,
            onToggleExpanded: () => toggledExpand++,
            onPlayWork: () => playedWork++,
            onMovementTap: (m) => tappedMovements.add(m.path),
          ),
        ),
        size: size,
      );

      expect(
        find.text('Berliner Philharmoniker · Herbert von Karajan'),
        findsOneWidget,
      );
      expect(find.text('Scene 8'), findsOneWidget);
      expect(find.text('Scene 9'), findsNothing);
      expect(find.text('Show all 10 movements'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('classical_recording_play_rec-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('classical_movement_opera/1.flac')),
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('classical_recording_expand_rec-1')),
      );
      await tester.tap(
        find.byKey(const ValueKey('classical_recording_expand_rec-1')),
      );
      await tester.pump();

      expect(playedWork, 1);
      expect(tappedMovements, ['opera/1.flac']);
      expect(toggledExpand, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports('ClassicalWorkGroupHeader renders title and Play work', (
    tester,
    size,
  ) async {
    var played = 0;
    var opened = 0;
    await pumpAt(
      tester,
      ClassicalWorkGroupHeader(
        workKey: 'mb:sym5',
        title: 'Symphony No. 5 in C minor, Op. 67',
        composer: 'Ludwig van Beethoven',
        onPlayWork: () => played++,
        onOpenWork: () => opened++,
      ),
      size: size,
    );

    await tester.tap(
      find.byKey(const ValueKey('classical_work_header_play_mb:sym5')),
    );
    await tester.tap(
      find.byKey(const ValueKey('classical_work_header_open_mb:sym5')),
    );
    await tester.pump();
    expect(played, 1);
    expect(opened, 1);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'ClassicalRecordingCard links each performer once and reports the name',
    (tester, size) async {
      final tapped = <String>[];
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: ClassicalRecordingCard(
            recording: const ClassicalRecordingItem(
              recordingKey: 'rec-1',
              soloist: 'Anne-Sophie Mutter; Herbert von Karajan',
              ensemble: 'Berliner Philharmoniker',
              conductor: 'Herbert von Karajan',
              movements: [
                ClassicalMovementItem(path: 'c/1.flac', title: 'Allegro'),
              ],
            ),
            onPlayWork: () {},
            onMovementTap: (_) {},
            onPerformerTap: tapped.add,
          ),
        ),
        size: size,
      );

      expect(find.text('More from'), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey(
            'classical_recording_performer_rec-1_Herbert von Karajan',
          ),
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const ValueKey(
            'classical_recording_performer_rec-1_Berliner Philharmoniker',
          ),
        ),
      );
      await tester.pump();
      expect(tapped, ['Berliner Philharmoniker']);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'ClassicalRecordingCard shows no performer links without a handler or tags',
    (tester, size) async {
      await pumpAt(
        tester,
        SingleChildScrollView(
          child: Column(
            children: [
              ClassicalRecordingCard(
                recording: const ClassicalRecordingItem(
                  recordingKey: 'rec-1',
                  conductor: 'Herbert von Karajan',
                  movements: [],
                ),
                onPlayWork: () {},
                onMovementTap: (_) {},
              ),
              ClassicalRecordingCard(
                recording: const ClassicalRecordingItem(
                  recordingKey: 'rec-2',
                  albumArtist: 'Various Artists',
                  movements: [],
                ),
                onPlayWork: () {},
                onMovementTap: (_) {},
                onPerformerTap: (_) {},
              ),
            ],
          ),
        ),
        size: size,
      );

      expect(find.text('More from'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'ClassicalPersonRecordingTile names the part, composer, year and album',
    (tester, size) async {
      final tapped = <String>[];
      await pumpAt(
        tester,
        ClassicalPersonRecordingTile(
          item: const ClassicalPersonRecordingItem(
            recordingKey: 'rec-mahler5',
            role: 'conductor',
            workKey: 'mb:mahler5',
            workTitle: 'Symphony No. 5',
            composer: 'Gustav Mahler',
            albumTitle: 'Mahler: Symphony No. 5',
            year: 1987,
          ),
          onTap: (item) => tapped.add(item.workKey),
        ),
        size: size,
      );

      expect(find.text('Symphony No. 5'), findsOneWidget);
      expect(
        find.text(
          'Conductor · Gustav Mahler · 1987 · From "Mahler: Symphony No. 5"',
        ),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(
          const ValueKey('classical_person_recording_conductor_rec-mahler5'),
        ),
      );
      await tester.pump();
      expect(tapped, ['mb:mahler5']);
      expect(tester.takeException(), isNull);
    },
  );

  testBothViewports(
    'ClassicalPersonRecordingTile prefers the instrument and drops a repeated album',
    (tester, size) async {
      await pumpAt(
        tester,
        ClassicalPersonRecordingTile(
          item: const ClassicalPersonRecordingItem(
            recordingKey: 'alb-recital',
            role: 'soloist',
            instrument: 'piano',
            workTitle: 'Recital',
            albumTitle: 'Recital',
          ),
          onTap: (_) {},
        ),
        size: size,
      );

      expect(find.text('Piano'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  test('ClassicalPersonRecordingItem labels each role in plain words', () {
    String label(String role) => ClassicalPersonRecordingItem(
      recordingKey: 'r',
      role: role,
      workTitle: 'w',
    ).roleLabel;
    expect(label('conductor'), 'Conductor');
    expect(label('ensemble'), 'Ensemble');
    expect(label('soloist'), 'Soloist');
    expect(label('performer'), 'Performer');
  });
}
