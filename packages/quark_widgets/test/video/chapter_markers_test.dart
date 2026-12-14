import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/video/chapter_markers/chapter_markers_painter.dart';

import '../support/pump.dart';

/// The ticks over a seek bar: one per chapter start inside the video, none
/// at its start or past its end, nothing while the length is unknown, and
/// never in the way of a scrub.
void main() {
  final markers = find.byKey(const ValueKey('chapter_markers'));
  const chapters = [
    ChapterItem(start: Duration.zero, title: 'Opening'),
    ChapterItem(start: Duration(seconds: 25), title: 'Middle'),
    ChapterItem(start: Duration(seconds: 75), title: 'End'),
    ChapterItem(start: Duration(seconds: 100), title: 'Past the end'),
  ];

  Future<void> pump(
    WidgetTester tester, {
    required Duration duration,
    Size size = wideViewport,
    VoidCallback? onTapBehind,
  }) => pumpAt(
    tester,
    SizedBox(
      height: 24,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              key: const ValueKey('bar'),
              onTap: onTapBehind,
              child: const ColoredBox(color: Colors.black),
            ),
          ),
          Positioned.fill(
            child: ChapterMarkers(chapters: chapters, duration: duration),
          ),
        ],
      ),
    ),
    size: size,
  );

  test('fractionsFor skips the start and anything at or past the end', () {
    expect(
      ChapterMarkers.fractionsFor(chapters, const Duration(seconds: 100)),
      [0.25, 0.75],
    );
    expect(ChapterMarkers.fractionsFor(chapters, Duration.zero), isEmpty);
  });

  testBothViewports('ticks span the bar it lies over', (tester, size) async {
    await pump(tester, duration: const Duration(seconds: 100), size: size);
    expect(markers, findsOneWidget);
    final painter = tester.widget<CustomPaint>(markers).painter!;
    expect((painter as ChapterMarkersPainter).fractions, [0.25, 0.75]);
    expect(tester.getSize(markers).width, size.width);
    expect(tester.takeException(), isNull);
  });

  testWidgets('draws nothing while the duration is unknown', (tester) async {
    await pump(tester, duration: Duration.zero);
    expect(markers, findsNothing);
  });

  testWidgets('a tap goes through to the bar', (tester) async {
    var taps = 0;
    await pump(
      tester,
      duration: const Duration(seconds: 100),
      onTapBehind: () => taps++,
    );
    await tester.tap(find.byKey(const ValueKey('bar')));
    expect(taps, 1);
  });
}
