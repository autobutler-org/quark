import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// The small window (#5840): it floats over the page without taking its
/// touches, stays inside the area however it is moved, and every button works
/// from a keyboard and has a name.
void main() {
  Finder key(String name) => find.byKey(ValueKey('floating_window$name'));
  final window = key('');

  late List<String> calls;
  setUp(() => calls = []);

  Future<void> pump(
    WidgetTester tester, {
    Size size = narrowViewport,
    bool isPlaying = true,
    String? error,
  }) => pumpAt(
    tester,
    Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => calls.add('page'),
        ),
        Positioned.fill(
          child: QuarkFloatingWindow(
            title: 'clip.mp4',
            isPlaying: isPlaying,
            error: error,
            onPlayPause: () => calls.add('play'),
            onExpand: () => calls.add('expand'),
            onClose: () => calls.add('close'),
            child: const ColoredBox(color: Colors.black),
          ),
        ),
      ],
    ),
    size: size,
  );

  testBothViewports('stays inside the area wherever it is dragged', (
    tester,
    size,
  ) async {
    await pump(tester, size: size);
    final area = Offset.zero & size;
    for (final to in const [
      Offset(-3000, 3000),
      Offset(3000, 3000),
      Offset(-3000, -3000),
      Offset(3000, -3000),
    ]) {
      await tester.drag(key('_picture'), to);
      await tester.pump();
      final at = tester.getRect(window);
      expect(area.expandToInclude(at), area);
      expect(at.left < size.width / 2 - at.width / 2, to.dx < 0);
      expect(at.top < size.height / 2 - at.height / 2, to.dy < 0);
      // Below the page's app bar.
      expect(at.top, greaterThanOrEqualTo(kToolbarHeight));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('follows the finger', (tester) async {
    await pump(tester, size: wideViewport);
    final from = tester.getTopLeft(window);
    final finger = await tester.startGesture(tester.getCenter(key('_picture')));
    await finger.moveBy(const Offset(-40, 40));
    await tester.pump();
    final start = tester.getTopLeft(window);
    await finger.moveBy(const Offset(-200, 100));
    await tester.pump();
    final moved = tester.getTopLeft(window) - start;
    expect(moved.dx, closeTo(-200, 0.01));
    expect(moved.dy, closeTo(100, 0.01));
    expect(from.dx, greaterThan(start.dx - 1));
    await finger.up();
  });

  testWidgets('the move button visits every corner', (tester) async {
    await pump(tester);
    final corners = <Offset>{tester.getTopLeft(window)};
    for (var i = 0; i < 3; i++) {
      await tester.tap(key('_move'));
      await tester.pump();
      corners.add(tester.getTopLeft(window));
    }
    expect(corners, hasLength(4));
    await tester.tap(key('_move'));
    await tester.pump();
    expect(corners.first, tester.getTopLeft(window));
  });

  testBothViewports('keeps clear of the keyboard, however little is left', (
    tester,
    size,
  ) async {
    await pump(tester, size: size);
    await tester.tap(key('_move'));
    for (final keyboard in [300.0, size.height - 150]) {
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await pumpAt(
        tester,
        QuarkFloatingWindow(
          title: 'clip.mp4',
          isPlaying: true,
          onPlayPause: () {},
          onExpand: () {},
          onClose: () {},
          child: const SizedBox.expand(),
        ),
        size: size,
        scaffold: false,
      );
      expect(
        tester.getRect(window).bottom,
        lessThanOrEqualTo(size.height - keyboard),
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('reports its buttons, and lets the page have the rest', (
    tester,
  ) async {
    await pump(tester);
    for (final name in ['_play', '_expand', '_close', '_picture']) {
      await tester.tap(key(name));
    }
    await tester.tapAt(const Offset(20, 600));
    expect(calls, ['play', 'expand', 'close', 'expand', 'page']);
  });

  testWidgets('works from a keyboard, and every button has a name', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, isPlaying: false);
    expect(find.bySemanticsLabel('Small window, clip.mp4'), findsOneWidget);
    final before = tester.getTopLeft(window);
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
    }
    expect(calls, ['play', 'expand', 'close']);
    expect(tester.getTopLeft(window), isNot(before));
    for (final name in ['Play', 'Move to another corner', 'Expand', 'Close']) {
      expect(find.byTooltip(name), findsOneWidget);
    }
    semantics.dispose();
  });

  testWidgets('an error takes the place of the picture', (tester) async {
    await pump(tester, error: "This video won't play here.");
    expect(find.text("This video won't play here."), findsOneWidget);
  });
}
