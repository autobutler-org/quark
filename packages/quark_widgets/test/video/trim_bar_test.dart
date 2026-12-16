import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The trim bar a video or a recording is cut with: its timestamps fit at any
/// text size (#2606), its handles stay on the track and keep a full touch
/// target clear of the playhead (#3431), and its colors follow the theme or
/// the overlay it sits on (#4930).
void main() {
  const startHandle = ValueKey('trim_bar_start_handle');
  const endHandle = ValueKey('trim_bar_end_handle');
  const playhead = ValueKey('trim_bar_playhead');

  Future<List<double>> pump(
    WidgetTester tester, {
    Size size = wideViewport,
    double start = 0.2,
    double end = 0.8,
    double position = 0.0,
    Duration duration = const Duration(minutes: 3, seconds: 25),
    Color? foreground,
    Brightness brightness = Brightness.dark,
  }) async {
    final changes = <double>[];
    await pumpAt(
      tester,
      Center(
        child: TrimBar(
          start: start,
          end: end,
          position: position,
          duration: duration,
          foreground: foreground,
          onStartChanged: changes.add,
          onEndChanged: (v) => changes.add(-v),
        ),
      ),
      size: size,
      brightness: brightness,
    );
    return changes;
  }

  testWidgets('never sets its timestamps smaller than 11', (tester) async {
    await pump(tester);

    for (final text in tester.widgetList<Text>(find.byType(Text))) {
      expect(text.style?.fontSize, greaterThanOrEqualTo(11));
    }
  });

  testLargeText('fits its timestamps', (tester, size) async {
    await pump(tester, size: size);

    expect(find.text('00:41.0'), findsOneWidget);
    expect(find.text('02:44.0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expectNoClippedText(tester);
  });

  testLargeText('keeps each handle centered on the track', (
    tester,
    size,
  ) async {
    await pump(tester, size: size);

    final track = tester.getRect(find.byType(Container).first);
    for (final key in [startHandle, endHandle]) {
      final rect = tester.getRect(find.byKey(key));
      expect(rect.center.dy, moreOrLessEquals(track.center.dy, epsilon: 0.5));
    }
  });

  testBothViewports('a playhead on the start handle neither hides nor blocks '
      'it', (tester, size) async {
    final changes = await pump(
      tester,
      size: size,
      start: 0.3,
      end: 0.6,
      position: 0.3,
      duration: const Duration(seconds: 6),
    );

    final handle = tester.getRect(find.byKey(startHandle));
    final line = tester.getRect(find.byKey(playhead));
    // A thin line, not a second circle the size of the handle.
    expect(line.width, lessThan(handle.width / 4));
    expect(line.center.dx, moreOrLessEquals(handle.center.dx, epsilon: 1));
    // The handle paints over the line and owns the touch.
    final hit = tester.hitTestOnBinding(handle.center);
    expect(
      hit.path.any(
        (e) => e.target == tester.renderObject(find.byKey(startHandle)),
      ),
      isTrue,
    );
    await tester.drag(find.byKey(startHandle), const Offset(-40, 0));
    expect(changes, isNotEmpty);
    expect(changes.every((v) => v >= 0), isTrue);
  });

  testBothViewports('both handles have a full touch target', (
    tester,
    size,
  ) async {
    await pump(tester, size: size, start: 0.3, end: 0.6, position: 0.3);

    for (final key in [startHandle, endHandle]) {
      final handleSize = tester.getSize(find.byKey(key));
      expect(handleSize.width, greaterThanOrEqualTo(kMinInteractiveDimension));
      expect(handleSize.height, greaterThanOrEqualTo(kMinInteractiveDimension));
    }
  });

  testBothViewports('the end handle stops a handle width short of the start', (
    tester,
    size,
  ) async {
    final changes = await pump(
      tester,
      size: size,
      start: 0.3,
      end: 0.6,
      position: 0.3,
    );

    await tester.drag(find.byKey(endHandle), Offset(-size.width, 0));
    final barWidth = size.width - 16.0;
    final closest = -changes.reduce((a, b) => a > b ? a : b);
    expect((closest - 0.3) * barWidth, greaterThanOrEqualTo(24 - 0.5));
  });

  testWidgets('draws its labels and playhead in the theme foreground', (
    tester,
  ) async {
    await pump(tester, brightness: Brightness.light);
    final foreground = QuarkTokens.of(
      tester.element(find.byType(TrimBar)),
    ).foreground;

    expect(tester.widget<Text>(find.text('00:41.0')).style?.color, foreground);
    expect(tester.widget<Container>(find.byKey(playhead)).color, foreground);
  });

  testWidgets('takes the foreground it is given over a video', (tester) async {
    const white = Color(0xFFFFFFFF);
    await pump(tester, brightness: Brightness.light, foreground: white);

    expect(tester.widget<Text>(find.text('00:41.0')).style?.color, white);
    expect(tester.widget<Container>(find.byKey(playhead)).color, white);
  });
}
