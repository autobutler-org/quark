import 'dart:ui' show SemanticsAction;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

const _duration = Duration(seconds: 3);
const _frames = 90;

/// One frame of the 30 fps clip the tests use.
Duration _frame(int index) =>
    LiveFrameStrip.timeOfFrame(index, _duration, _frames);

/// Pumps a strip and records what it calls back with.
class _Harness {
  final scrubs = <Duration>[];
  final ends = <Duration>[];
  final steps = <int>[];
  int submits = 0;
  final tileRequests = <int>{};

  Widget strip({
    Duration position = const Duration(milliseconds: 1500),
    Duration? keyPosition,
    Duration? originalPosition,
    bool isLoading = false,
    bool enabled = true,
    bool tilesLoaded = true,
  }) => LiveFrameStrip(
    duration: _duration,
    frameCount: _frames,
    position: position,
    keyPosition: keyPosition,
    originalPosition: originalPosition,
    isLoading: isLoading,
    enabled: enabled,
    tileBuilder: (context, index, count) {
      tileRequests.add(count);
      return tilesLoaded
          ? ColoredBox(
              key: ValueKey('tile_$index'),
              color: Colors.teal,
              child: const SizedBox(width: 40, height: 56),
            )
          : null;
    },
    onScrub: scrubs.add,
    onScrubEnd: ends.add,
    onStep: steps.add,
    onSubmit: () => submits++,
  );
}

Rect _stripRect(WidgetTester tester) =>
    tester.getRect(find.byKey(const ValueKey('live_key_photo_strip')));

void main() {
  test('frames snap to the clip\'s frame rate', () {
    expect(LiveFrameStrip.frameAt(Duration.zero, _duration, _frames), 0);
    expect(
      LiveFrameStrip.frameAt(
        const Duration(milliseconds: 1110),
        _duration,
        _frames,
      ),
      33,
    );
    expect(LiveFrameStrip.frameAt(_duration * 2, _duration, _frames), 89);
    expect(_frame(45), const Duration(milliseconds: 1500));
  });

  testBothViewports('fits, at most 640 wide, one tile per 40 pixels', (
    tester,
    size,
  ) async {
    final h = _Harness();
    await pumpAt(tester, h.strip(), size: size);
    expect(tester.takeException(), isNull);
    final strip = _stripRect(tester);
    // The step buttons sit either side, inside the 640 the whole row takes.
    expect(strip.width, lessThanOrEqualTo(LiveFrameStrip.maxWidth));
    expect(strip.left, greaterThanOrEqualTo(0));
    expect(strip.right, lessThanOrEqualTo(size.width));
    expect(
      h.tileRequests,
      contains((strip.width / LiveFrameStrip.tileWidth).floor()),
    );
    for (final key in ['live_key_photo_prev', 'live_key_photo_next']) {
      final button = tester.getSize(find.byKey(ValueKey(key)));
      expect(button.width, greaterThanOrEqualTo(44), reason: key);
      expect(button.height, greaterThanOrEqualTo(44), reason: key);
    }
  });

  testWidgets('motion-loading: skeleton tiles, nothing moves', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.strip(isLoading: true));
    expect(find.byKey(const ValueKey('tile_2')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('live_key_photo_next')));
    await tester.tapAt(_stripRect(tester).center);
    await tester.pump();
    expect(h.steps, isEmpty);
    expect(h.scrubs, isEmpty);
  });

  testWidgets('frames-partial: a tile not loaded is a skeleton, and the strip '
      'already scrubs', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.strip(tilesLoaded: false));
    expect(find.byKey(const ValueKey('tile_2')), findsNothing);
    await tester.tapAt(_stripRect(tester).centerLeft + const Offset(1, 40));
    await tester.pump();
    expect(h.ends, [Duration.zero]);
  });

  testWidgets('a tap jumps the handle to the frame under it', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.strip());
    final rect = _stripRect(tester);
    await tester.tapAt(Offset(rect.left + rect.width * 0.75, rect.bottom - 30));
    await tester.pump();
    final want = LiveFrameStrip.frameAt(_duration * 0.75, _duration, _frames);
    expect(h.ends.single, _frame(want));
  });

  testWidgets('a drag follows the finger and ends where it lifts', (
    tester,
  ) async {
    final h = _Harness();
    await pumpAt(tester, h.strip());
    final rect = _stripRect(tester);
    final gesture = await tester.startGesture(
      Offset(rect.left + 10, rect.bottom - 30),
    );
    await gesture.moveBy(const Offset(40, 0));
    await gesture.moveBy(Offset(rect.width, 0));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(h.scrubs, isNotEmpty);
    expect(h.scrubs.last, _frame(_frames - 1));
    expect(h.ends, isNotEmpty);
  });

  testWidgets('step buttons move a frame, and stop at the ends', (
    tester,
  ) async {
    final h = _Harness();
    await pumpAt(tester, h.strip());
    await tester.tap(find.byKey(const ValueKey('live_key_photo_prev')));
    await tester.tap(find.byKey(const ValueKey('live_key_photo_next')));
    expect(h.steps, [-1, 1]);

    await pumpAt(tester, h.strip(position: Duration.zero));
    await tester.tap(find.byKey(const ValueKey('live_key_photo_prev')));
    await pumpAt(tester, h.strip(position: _frame(_frames - 1)));
    await tester.tap(find.byKey(const ValueKey('live_key_photo_next')));
    expect(h.steps, [-1, 1]);
  });

  testWidgets('the keyboard moves the slider and Enter submits', (
    tester,
  ) async {
    final h = _Harness();
    await pumpAt(tester, h.strip());
    await tester.tapAt(_stripRect(tester).center);
    await tester.pump();
    h.ends.clear();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(h.steps, [1, -1, 10, -10]);

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    expect(h.ends, [Duration.zero, _frame(_frames - 1)]);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(h.submits, 1);
  });

  testWidgets('reads as a slider: "Frame 34 of 90, 1.1 seconds"', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final h = _Harness();
    await pumpAt(tester, h.strip(position: _frame(33)));
    final node = tester.getSemantics(
      find.byKey(const ValueKey('live_key_photo_strip')),
    );
    expect(node.value, 'Frame 34 of 90, 1.1 seconds');
    expect(node.increasedValue, 'Frame 35 of 90, 1.1 seconds');
    expect(node.decreasedValue, 'Frame 33 of 90, 1.1 seconds');
    tester.semantics.performAction(
      find.semantics.byValue('Frame 34 of 90, 1.1 seconds'),
      SemanticsAction.increase,
    );
    expect(h.steps, [1]);
    semantics.dispose();
  });

  testWidgets('at-key and at-original: the markers show where each is', (
    tester,
  ) async {
    final h = _Harness();
    await pumpAt(
      tester,
      h.strip(
        keyPosition: _frame(20),
        originalPosition: _frame(45),
        position: _frame(45),
      ),
    );
    final keyMarker = tester.getCenter(
      find.byKey(const ValueKey('live_key_photo_key_marker')),
    );
    final originalMarker = tester.getCenter(
      find.byKey(const ValueKey('live_key_photo_original_marker')),
    );
    expect(keyMarker.dx, lessThan(originalMarker.dx));

    await pumpAt(tester, h.strip());
    expect(
      find.byKey(const ValueKey('live_key_photo_key_marker')),
      findsNothing,
    );
  });

  testWidgets('saving: a strip not enabled locks everything', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.strip(enabled: false));
    await tester.tap(find.byKey(const ValueKey('live_key_photo_next')));
    await tester.tapAt(_stripRect(tester).center);
    await tester.pump();
    expect(h.steps, isEmpty);
    expect(h.ends, isEmpty);
  });

  testWidgets('the preview tile fades in only while dragging', (tester) async {
    final h = _Harness();
    await pumpAt(tester, h.strip());
    double previewOpacity() => tester
        .widget<AnimatedOpacity>(find.byType(AnimatedOpacity).first)
        .opacity;
    expect(previewOpacity(), 0);
    final rect = _stripRect(tester);
    final gesture = await tester.startGesture(
      Offset(rect.center.dx, rect.bottom - 30),
    );
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(previewOpacity(), 1);
    expect(
      tester
          .widget<AnimatedOpacity>(find.byType(AnimatedOpacity).first)
          .duration,
      const Duration(milliseconds: 150),
    );
    await gesture.up();
    await tester.pump();
    expect(previewOpacity(), 0);
  });

  testWidgets('reduced motion: nothing fades or scales', (tester) async {
    final h = _Harness();
    await pumpAt(
      tester,
      Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(disableAnimations: true),
          child: h.strip(),
        ),
      ),
    );
    final rect = _stripRect(tester);
    final gesture = await tester.startGesture(
      Offset(rect.center.dx, rect.bottom - 30),
    );
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(
      tester
          .widget<AnimatedOpacity>(find.byType(AnimatedOpacity).first)
          .duration,
      Duration.zero,
    );
    await gesture.up();

    final press = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('live_key_photo_next'))),
    );
    await tester.pump();
    expect(
      tester
          .widget<AnimatedScale>(
            find.descendant(
              of: find.byKey(const ValueKey('live_key_photo_next')),
              matching: find.byType(AnimatedScale),
            ),
          )
          .scale,
      1,
    );
    await press.up();
  });
}
