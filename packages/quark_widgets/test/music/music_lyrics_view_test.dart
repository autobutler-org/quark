import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The lyrics panel: its loading, error and plain-language empty states,
/// binary-searched current synced line, seeking by tapping a line, pausing
/// auto-follow on manual drag with the "Back to current line" pill (and
/// resuming on tap, seek, or 5 s idle), screen-reader semantics, high-contrast
/// themes, flexible height, and reduced motion.
void main() {
  final synced = [
    for (var i = 0; i < 40; i++)
      MusicLyricLine(
        time: Duration(seconds: 2 * i),
        text: 'Line $i',
      ),
  ];

  double offset(WidgetTester tester) => tester
      .state<ScrollableState>(
        find.descendant(
          of: find.byKey(const ValueKey('music_lyrics_view')),
          matching: find.byType(Scrollable),
        ),
      )
      .position
      .pixels;

  TextStyle styleOf(WidgetTester tester, int i) =>
      tester.widget<Text>(find.byKey(ValueKey('music_lyrics_line_$i'))).style!;

  testBothViewports('shows loading, error and plain-language empty states', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      const MusicLyricsView(lines: [], isLoading: true),
      size: size,
    );
    expect(find.byType(QuarkLoader), findsOneWidget);

    await pumpAt(
      tester,
      const MusicLyricsView(lines: [], error: "Couldn't load the lyrics."),
      size: size,
    );
    expect(find.text("Couldn't load the lyrics."), findsOneWidget);

    await pumpAt(tester, const MusicLyricsView(lines: []), size: size);
    expect(find.text('No lyrics for this song yet'), findsOneWidget);
    expect(find.text('No lyrics are saved with this song.'), findsOneWidget);
    expect(find.textContaining('.lrc'), findsNothing);
    expect(find.byKey(const ValueKey('music_lyrics_add')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testBothViewports(
    'offers adding and editing lyrics when given the callbacks',
    (tester, size) async {
      final log = <String>[];
      await pumpAt(
        tester,
        MusicLyricsView(lines: const [], onAdd: () => log.add('add')),
        size: size,
      );
      expect(find.text('You can add lyrics yourself.'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('music_lyrics_add')));

      await pumpAt(
        tester,
        MusicLyricsView(
          lines: synced,
          synced: true,
          onEdit: () => log.add('edit'),
        ),
        size: size,
      );
      expect(find.byTooltip('Edit lyrics'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('music_lyrics_edit')));

      expect(log, ['add', 'edit']);
      expect(tester.takeException(), isNull);

      // Without the callback, shown lyrics have no edit button.
      await pumpAt(tester, MusicLyricsView(lines: synced), size: size);
      expect(find.byKey(const ValueKey('music_lyrics_edit')), findsNothing);
    },
  );

  testBothViewports('lights the line sung at the position and fills parent', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      MusicLyricsView(
        lines: synced,
        synced: true,
        position: const Duration(seconds: 5),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(styleOf(tester, 2).fontWeight, FontWeight.w700);
    expect(styleOf(tester, 1).fontWeight, FontWeight.w400);
    expect(styleOf(tester, 3).fontWeight, FontWeight.w400);
    expect(
      tester.getSize(find.byKey(const ValueKey('music_lyrics_view'))).height,
      size.height,
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('falls back to defaultHeight inside unbounded parent', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SingleChildScrollView(
        child: MusicLyricsView(
          lines: synced.take(5).toList(),
          synced: true,
          position: const Duration(seconds: 2),
        ),
      ),
      size: size,
    );
    await tester.pumpAndSettle();

    expect(
      tester.getSize(find.byKey(const ValueKey('music_lyrics_view'))).height,
      MusicLyricsView.defaultHeight,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'binary search handles before-first, exact, and duplicate times',
    (tester) async {
      const lines = [
        MusicLyricLine(time: Duration(seconds: 5), text: 'First'),
        MusicLyricLine(time: Duration(seconds: 10), text: 'Second A'),
        MusicLyricLine(time: Duration(seconds: 10), text: 'Second B'),
        MusicLyricLine(time: Duration(seconds: 20), text: 'Last'),
      ];

      // Before first line: nothing highlighted.
      await pumpAt(
        tester,
        const MusicLyricsView(
          lines: lines,
          synced: true,
          position: Duration(seconds: 2),
        ),
      );
      await tester.pumpAndSettle();
      for (var i = 0; i < lines.length; i++) {
        expect(styleOf(tester, i).fontWeight, FontWeight.w400);
      }

      // Duplicate timestamp picks the last matching line.
      await pumpAt(
        tester,
        const MusicLyricsView(
          lines: lines,
          synced: true,
          position: Duration(seconds: 10),
        ),
      );
      await tester.pumpAndSettle();
      expect(styleOf(tester, 1).fontWeight, FontWeight.w400);
      expect(styleOf(tester, 2).fontWeight, FontWeight.w700);

      // Past the last line stays on the last line.
      await pumpAt(
        tester,
        const MusicLyricsView(
          lines: lines,
          synced: true,
          position: Duration(seconds: 99),
        ),
      );
      await tester.pumpAndSettle();
      expect(styleOf(tester, 3).fontWeight, FontWeight.w700);
    },
  );

  testWidgets('a pause between verses shows a note', (tester) async {
    await pumpAt(
      tester,
      const MusicLyricsView(lines: [MusicLyricLine(text: '')]),
    );
    expect(find.text('♪'), findsOneWidget);
  });

  testWidgets('tapping a synced line seeks to it with clear semantics', (
    tester,
  ) async {
    final seeks = <Duration>[];

    await pumpAt(
      tester,
      MusicLyricsView(
        lines: const [
          MusicLyricLine(time: Duration.zero, text: 'Opening'),
          MusicLyricLine(time: Duration(minutes: 1, seconds: 24), text: 'Line'),
          MusicLyricLine(time: Duration(minutes: 2), text: ''),
        ],
        synced: true,
        position: Duration.zero,
        onSeek: seeks.add,
      ),
    );
    await tester.pumpAndSettle();
    await expectTapTargetGuidelines(tester);

    final handle = tester.ensureSemantics();
    final lineSemantics = tester.getSemantics(
      find.byKey(const ValueKey('music_lyrics_line_1')),
    );
    expect(lineSemantics.label, 'Jump to 1:24, Line');

    final pauseSemantics = tester.getSemantics(
      find.byKey(const ValueKey('music_lyrics_line_2')),
    );
    expect(pauseSemantics.label, 'Jump to 2:00, instrumental pause');
    handle.dispose();

    await tester.tap(find.byKey(const ValueKey('music_lyrics_line_1')));
    expect(seeks, [const Duration(minutes: 1, seconds: 24)]);
  });

  testWidgets('lines that are not synced do not seek, light up, or show pill', (
    tester,
  ) async {
    final seeks = <Duration>[];
    await pumpAt(
      tester,
      MusicLyricsView(
        lines: [
          for (var i = 0; i < 30; i++) MusicLyricLine(text: 'Plain line $i'),
        ],
        position: const Duration(minutes: 1),
        onSeek: seeks.add,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('music_lyrics_line_1')));
    await tester.drag(
      find.byKey(const ValueKey('music_lyrics_view')),
      const Offset(0, -200),
    );
    await tester.pump();

    expect(seeks, isEmpty);
    expect(styleOf(tester, 0).fontWeight, FontWeight.w400);
    expect(styleOf(tester, 1).fontWeight, FontWeight.w400);
    expect(
      find.byKey(const ValueKey('music_lyrics_resume_follow')),
      findsNothing,
    );
  });

  Future<void> playTo(
    WidgetTester tester,
    Duration position, {
    ValueChanged<Duration>? onSeek,
  }) => pumpAt(
    tester,
    MusicLyricsView(
      height: 320,
      lines: synced,
      synced: true,
      position: position,
      onSeek: onSeek,
    ),
  );

  testWidgets('follows playback with a smooth scroll', (tester) async {
    await playTo(tester, Duration.zero);
    await tester.pumpAndSettle();
    final start = offset(tester);

    await playTo(tester, const Duration(seconds: 60));
    await tester.pump(const Duration(milliseconds: 50));
    final midway = offset(tester);
    await tester.pumpAndSettle();

    expect(midway, greaterThan(start));
    expect(offset(tester), greaterThan(midway));
  });

  testWidgets('under reduced motion follows playback with a jump', (
    tester,
  ) async {
    reduceMotion(tester);
    await playTo(tester, Duration.zero);
    await tester.pumpAndSettle();
    final start = offset(tester);

    await playTo(tester, const Duration(seconds: 60));
    final jumped = offset(tester);
    await tester.pumpAndSettle();

    expect(jumped, greaterThan(start));
    expect(offset(tester), jumped);
  });

  testWidgets(
    'manual drag pauses auto-follow, shows Back to current line, and resumes on tap',
    (tester) async {
      await playTo(tester, const Duration(seconds: 40));
      await tester.pumpAndSettle();
      final followed = offset(tester);

      await tester.drag(
        find.byKey(const ValueKey('music_lyrics_view')),
        const Offset(0, 300),
      );
      await tester.pump();

      final dragged = offset(tester);
      expect(dragged, lessThan(followed));
      expect(
        find.byKey(const ValueKey('music_lyrics_resume_follow')),
        findsOneWidget,
      );
      expect(find.text('Back to current line'), findsOneWidget);

      // Next line arrives while paused: highlight updates, scroll stays put.
      await playTo(tester, const Duration(seconds: 42));
      await tester.pump(const Duration(milliseconds: 400));
      expect(styleOf(tester, 21).fontWeight, FontWeight.w700);
      expect(offset(tester), closeTo(dragged, 2.0));

      // Tapping the pill resumes auto-follow and hides the pill.
      await tester.tap(
        find.byKey(const ValueKey('music_lyrics_resume_follow')),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('music_lyrics_resume_follow')),
        findsNothing,
      );
      expect(offset(tester), greaterThan(dragged));
    },
  );

  testWidgets('auto-follow resumes after 5 seconds of scroll idle', (
    tester,
  ) async {
    await playTo(tester, const Duration(seconds: 40));
    await tester.pumpAndSettle();
    final followed = offset(tester);

    await tester.drag(
      find.byKey(const ValueKey('music_lyrics_view')),
      const Offset(0, 300),
    );
    await tester.pump();
    final dragged = offset(tester);
    expect(dragged, lessThan(followed));
    expect(
      find.byKey(const ValueKey('music_lyrics_resume_follow')),
      findsOneWidget,
    );

    // Wait out the 5-second idle timer and settle the scroll animation.
    await tester.pump(MusicLyricsView.autoResumeDelay);
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('music_lyrics_resume_follow')),
      findsNothing,
    );
    expect(offset(tester), closeTo(followed, 4.0));
  });

  testWidgets('tapping a synced line while paused seeks and resumes follow', (
    tester,
  ) async {
    final seeks = <Duration>[];
    await playTo(tester, const Duration(seconds: 40), onSeek: seeks.add);
    await tester.pumpAndSettle();

    await tester.drag(
      find.byKey(const ValueKey('music_lyrics_view')),
      const Offset(0, 300),
    );
    await tester.pump();
    expect(
      find.byKey(const ValueKey('music_lyrics_resume_follow')),
      findsOneWidget,
    );

    // Find a visible line near the current scroll viewport and tap it.
    await tester.tap(find.byKey(const ValueKey('music_lyrics_line_14')));
    await tester.pumpAndSettle();

    expect(seeks, [const Duration(seconds: 28)]);
    expect(
      find.byKey(const ValueKey('music_lyrics_resume_follow')),
      findsNothing,
    );
  });

  testWidgets('seeking before first timestamp scrolls calmly back to top', (
    tester,
  ) async {
    final laterStart = [
      for (var i = 0; i < 30; i++)
        MusicLyricLine(
          time: Duration(seconds: 10 + 2 * i),
          text: 'Line $i',
        ),
    ];
    await pumpAt(
      tester,
      MusicLyricsView(
        height: 320,
        lines: laterStart,
        synced: true,
        position: const Duration(seconds: 50),
      ),
    );
    await tester.pumpAndSettle();
    expect(offset(tester), greaterThan(0));

    await pumpAt(
      tester,
      MusicLyricsView(
        height: 320,
        lines: laterStart,
        synced: true,
        position: const Duration(seconds: 2),
      ),
    );
    await tester.pumpAndSettle();
    expect(offset(tester), 0);
  });

  testWidgets('renders cleanly in high-contrast light and dark themes', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      final tokens = QuarkThemeColor.classic.tokensFor(
        brightness,
        highContrast: true,
      );
      await pumpAt(
        tester,
        MusicLyricsView(
          lines: synced.take(10).toList(),
          synced: true,
          position: const Duration(seconds: 4),
          onSeek: (_) {},
        ),
        theme: QuarkTheme.from(tokens, brightness),
      );
      await tester.pumpAndSettle();
      expect(styleOf(tester, 2).color, tokens.primary);
      expect(styleOf(tester, 1).color, tokens.mutedForeground);
      expect(tester.takeException(), isNull);
    }
  });
}
