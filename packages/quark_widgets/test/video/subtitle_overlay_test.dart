import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The subtitle lines over a video: the cues active at the position, sized
/// from the height they are given, in the viewer's color and edge, never
/// taking a tap.
void main() {
  final text = find.byKey(const ValueKey('subtitle_overlay_text'));
  const cues = [
    SubtitleCue(
      start: Duration(seconds: 1),
      end: Duration(seconds: 3),
      text: 'Hello there',
    ),
    SubtitleCue(
      start: Duration(seconds: 2),
      end: Duration(seconds: 4),
      text: 'Overlapping line',
    ),
  ];

  Future<void> pump(
    WidgetTester tester, {
    required Duration position,
    SubtitleAppearance appearance = const SubtitleAppearance(),
    Size size = wideViewport,
    VoidCallback? onTapBehind,
  }) => pumpAt(
    tester,
    Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            key: const ValueKey('behind'),
            onTap: onTapBehind,
            child: const ColoredBox(color: Colors.black),
          ),
        ),
        Positioned.fill(
          child: SubtitleOverlay(
            cues: cues,
            position: position,
            appearance: appearance,
          ),
        ),
      ],
    ),
    size: size,
  );

  testWidgets('shows nothing before, between and after cues', (tester) async {
    for (final at in [Duration.zero, const Duration(seconds: 4)]) {
      await pump(tester, position: at);
      expect(text, findsNothing, reason: 'at $at');
    }
  });

  testWidgets('a cue shows from its start until just before its end', (
    tester,
  ) async {
    await pump(tester, position: const Duration(seconds: 1));
    expect(tester.widget<Text>(text).data, 'Hello there');
    await pump(tester, position: const Duration(milliseconds: 3500));
    expect(tester.widget<Text>(text).data, 'Overlapping line');
  });

  testWidgets('overlapping cues stack, the earliest first', (tester) async {
    await pump(tester, position: const Duration(milliseconds: 2500));
    expect(tester.widget<Text>(text).data, 'Hello there\nOverlapping line');
  });

  testWidgets('draws in the chosen color, outlined or boxed', (tester) async {
    await pump(
      tester,
      position: const Duration(seconds: 1),
      appearance: const SubtitleAppearance(color: SubtitleColor.yellow),
    );
    expect(tester.widget<Text>(text).style?.color, SubtitleColor.yellow.color);
    // The outline is a stroked copy under the fill.
    expect(find.text('Hello there'), findsNWidgets(2));
    expect(find.byType(DecoratedBox), findsNothing);

    await pump(
      tester,
      position: const Duration(seconds: 1),
      appearance: const SubtitleAppearance(edge: SubtitleEdge.box),
    );
    expect(find.text('Hello there'), findsOneWidget);
    expect(
      find.ancestor(of: text, matching: find.byType(DecoratedBox)),
      findsOneWidget,
    );
  });

  testWidgets('taps go through to the video', (tester) async {
    var taps = 0;
    await pump(
      tester,
      position: const Duration(seconds: 1),
      onTapBehind: () => taps++,
    );
    await tester.tap(text, warnIfMissed: false);
    expect(taps, 1);
  });

  testBothViewports('sizes the text from the height, within bounds', (
    tester,
    size,
  ) async {
    double fontSize(SubtitleSize s) =>
        tester.widget<Text>(text).style!.fontSize!;
    final sizes = <double>[];
    for (final s in SubtitleSize.values) {
      await pump(
        tester,
        position: const Duration(seconds: 1),
        appearance: SubtitleAppearance(size: s),
        size: size,
      );
      sizes.add(fontSize(s));
      expect(fontSize(s), inInclusiveRange(12, 56));
    }
    expect(
      sizes[0] < sizes[1] && sizes[1] < sizes[2],
      isTrue,
      reason: '$sizes',
    );
    expect(tester.takeException(), isNull);
  });

  testBothViewports('a long line wraps rather than overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      SizedBox(
        width: size.width,
        height: 200,
        child: SubtitleOverlay(
          cues: [
            SubtitleCue(
              start: Duration.zero,
              end: const Duration(seconds: 1),
              text: List.filled(40, 'word').join(' '),
            ),
          ],
          position: Duration.zero,
          appearance: const SubtitleAppearance(size: SubtitleSize.large),
        ),
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(tester.getSize(text).width, lessThanOrEqualTo(size.width));
  });
}
