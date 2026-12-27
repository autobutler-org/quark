import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

/// The cursor a mouse resting on the middle of [finder] shows.
Future<MouseCursor?> cursorOver(WidgetTester tester, Finder finder) =>
    cursorAt(tester, tester.getCenter(finder));

/// The cursor a mouse resting at [position] shows.
Future<MouseCursor?> cursorAt(WidgetTester tester, Offset position) async {
  tester.binding.handlePointerEvent(
    PointerHoverEvent(
      kind: PointerDeviceKind.mouse,
      device: 1,
      position: position,
    ),
  );
  await tester.pump();
  return RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1);
}
