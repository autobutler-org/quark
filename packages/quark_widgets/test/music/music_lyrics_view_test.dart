import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The lyrics panel: its loading, error and empty states, the current synced
/// line, seeking by tapping a line, and following playback, smoothly or, under
/// reduced motion, at once.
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

  testBothViewports('shows loading, error and empty states', (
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
    expect(find.text('No lyrics'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('lights the line sung at the position and fits', (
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
    expect(tester.takeException(), isNull);
  });

  testWidgets('a pause between verses shows a note', (tester) async {
    await pumpAt(
      tester,
      const MusicLyricsView(lines: [MusicLyricLine(text: '')]),
    );
    expect(find.text('♪'), findsOneWidget);
  });

  testWidgets('tapping a synced line seeks to it, a full tap target', (
    tester,
  ) async {
    final seeks = <Duration>[];
    await pumpAt(
      tester,
      MusicLyricsView(lines: synced, synced: true, onSeek: seeks.add),
    );
    await tester.pumpAndSettle();
    await expectTapTargetGuidelines(tester);
    await tester.tap(find.byKey(const ValueKey('music_lyrics_line_1')));

    expect(seeks, [const Duration(seconds: 2)]);
  });

  testWidgets('lines that are not synced do not seek or light up', (
    tester,
  ) async {
    final seeks = <Duration>[];
    await pumpAt(
      tester,
      MusicLyricsView(
        lines: const [
          MusicLyricLine(text: 'One'),
          MusicLyricLine(text: 'Two'),
        ],
        position: const Duration(minutes: 1),
        onSeek: seeks.add,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('music_lyrics_line_1')));

    expect(seeks, isEmpty);
    expect(styleOf(tester, 0).fontWeight, FontWeight.w400);
    expect(styleOf(tester, 1).fontWeight, FontWeight.w400);
  });

  Future<void> playTo(WidgetTester tester, Duration position) => pumpAt(
    tester,
    MusicLyricsView(lines: synced, synced: true, position: position),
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
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await playTo(tester, Duration.zero);
    await tester.pumpAndSettle();
    final start = offset(tester);

    await playTo(tester, const Duration(seconds: 60));
    final jumped = offset(tester);
    await tester.pumpAndSettle();

    expect(jumped, greaterThan(start));
    expect(offset(tester), jumped);
  });
}
