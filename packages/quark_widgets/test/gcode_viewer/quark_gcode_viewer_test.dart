// cspell:ignore gcode toolpath
import 'dart:convert';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';
import 'package:quark_widgets/src/gcode_viewer/quark_gcode_viewer/gcode_layer_painter.dart';

import '../support/pump.dart';

/// Three square layers, 20 mm across, with a travel into each.
QuarkGcodeToolpath threeLayers() {
  final gcode = StringBuffer('G90\nM82\n');
  var e = 0;
  for (var layer = 1; layer <= 3; layer++) {
    gcode
      ..writeln('G1 Z${(layer * 0.2).toStringAsFixed(1)}')
      ..writeln('G0 X5 Y5')
      ..writeln('G1 X25 Y5 E${++e}')
      ..writeln('G1 X25 Y25 E${++e}')
      ..writeln('G1 X5 Y25 E${++e}')
      ..writeln('G1 X5 Y5 E${++e}')
      ..writeln('G0 X0 Y0');
  }
  return parseQuarkGcode(Uint8List.fromList(utf8.encode(gcode.toString())));
}

/// `QuarkGcodeViewer` (#3229): every state, the scrubber, the buttons, and
/// that touch, mouse and keyboard all move the view or the layer.
void main() {
  const canvas = ValueKey('gcode_viewer_canvas');
  final toolpath = threeLayers();

  GcodeLayerPainter painter(WidgetTester tester) {
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byKey(canvas),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is CustomPaint && widget.painter is GcodeLayerPainter,
        ),
      ),
    );
    return paint.painter! as GcodeLayerPainter;
  }

  testWidgets('shows a loader with the progress while loading', (tester) async {
    await pumpAt(
      tester,
      const QuarkGcodeViewer(
        toolpath: null,
        isLoading: true,
        loadProgress: 0.25,
      ),
    );
    expect(find.byType(QuarkLoader), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(const ValueKey('gcode_viewer_progress')),
    );
    expect(bar.value, 0.25);
    expect(find.byKey(canvas), findsNothing);
  });

  testWidgets('shows a loader without a bar when progress is unknown', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkGcodeViewer(toolpath: null, isLoading: true),
    );
    expect(find.byKey(const ValueKey('gcode_viewer_progress')), findsNothing);
  });

  testWidgets('shows the error with a Retry button', (tester) async {
    var retried = 0;
    await pumpAt(
      tester,
      QuarkGcodeViewer(
        toolpath: null,
        error: "Couldn't load the toolpath.",
        onRetry: () => retried++,
      ),
    );
    expect(find.text("Couldn't load the toolpath."), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_retry')));
    expect(retried, 1);
  });

  testWidgets('shows the empty state for a toolpath with no layers', (
    tester,
  ) async {
    await pumpAt(
      tester,
      const QuarkGcodeViewer(toolpath: QuarkGcodeToolpath.empty),
    );
    expect(find.text('Nothing to show'), findsOneWidget);
  });

  testBothViewports('lays out the layer, scrubber and stats', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkGcodeViewer(
        toolpath: toolpath,
        layer: 1,
        onLayerChanged: (_) {},
        onShowTravelsChanged: (_) {},
        statusLabel: 'GCODE · 2 KB',
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(find.byKey(canvas), findsOneWidget);
    expect(painter(tester).layer, 1);
    expect(find.text('Layer 2 of 3 · Z 0.40 mm'), findsOneWidget);
    expect(find.text('X 20 · Y 20 · Z 0.6 mm'), findsOneWidget);
    expect(find.text('3 layers'), findsOneWidget);
    expect(find.text('GCODE · 2 KB'), findsOneWidget);
    expect(find.byKey(const ValueKey('gcode_viewer_truncated')), findsNothing);
    expect(tester.getSize(find.byKey(canvas)).height, greaterThan(200));
  });

  testBothViewports('says when only the lower layers were read', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      QuarkGcodeViewer(toolpath: toolpath.truncated()),
      size: size,
    );
    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('gcode_viewer_truncated')),
      findsOneWidget,
    );
  });

  testWidgets('clamps a layer past the top to the last one', (tester) async {
    await pumpAt(tester, QuarkGcodeViewer(toolpath: toolpath, layer: 99));
    expect(painter(tester).layer, 2);
    expect(find.text('Layer 3 of 3 · Z 0.60 mm'), findsOneWidget);
  });

  testWidgets('the step buttons and slider pick a layer', (tester) async {
    final picked = <int>[];
    await pumpAt(
      tester,
      QuarkGcodeViewer(
        toolpath: toolpath,
        layer: 1,
        onLayerChanged: picked.add,
      ),
    );
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_layer_up')));
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_layer_down')));
    final slider = tester.widget<Slider>(
      find.byKey(const ValueKey('gcode_viewer_layer_slider')),
    );
    slider.onChanged!(0);
    expect(picked, [2, 0, 0]);
  });

  testWidgets('the step buttons stop at the ends', (tester) async {
    await pumpAt(
      tester,
      QuarkGcodeViewer(toolpath: toolpath, layer: 2, onLayerChanged: (_) {}),
    );
    final up = tester.widget<IconButton>(
      find.descendant(
        of: find.byKey(const ValueKey('gcode_viewer_layer_up')),
        matching: find.byType(IconButton),
      ),
    );
    expect(up.onPressed, isNull);
  });

  testWidgets('the keyboard changes the layer once the canvas has focus', (
    tester,
  ) async {
    final picked = <int>[];
    await pumpAt(
      tester,
      QuarkGcodeViewer(
        toolpath: toolpath,
        layer: 1,
        onLayerChanged: picked.add,
      ),
    );
    await tester.tap(find.byKey(canvas));
    await tester.pump(kDoubleTapTimeout);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    expect(picked, [2, 0, 2, 0]);
  });

  testWidgets('the travels toggle reports the opposite state', (tester) async {
    final changes = <bool>[];
    await pumpAt(
      tester,
      QuarkGcodeViewer(
        toolpath: toolpath,
        showTravels: true,
        onShowTravelsChanged: changes.add,
      ),
    );
    expect(painter(tester).showTravels, isTrue);
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_travels_toggle')));
    expect(changes, [false]);
  });

  testWidgets('zoom buttons, keys, wheel and reset move the view', (
    tester,
  ) async {
    await pumpAt(tester, QuarkGcodeViewer(toolpath: toolpath));
    expect(painter(tester).zoom, 1);
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_zoom_in')));
    await tester.pump();
    expect(painter(tester).zoom, QuarkGcodeViewer.zoomStep);
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_zoom_out')));
    await tester.pump();
    expect(painter(tester).zoom, closeTo(1, 1e-9));

    await tester.tap(find.byKey(canvas));
    await tester.pump(kDoubleTapTimeout);
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await tester.pump();
    expect(painter(tester).zoom, QuarkGcodeViewer.zoomStep);

    final center = tester.getCenter(find.byKey(canvas));
    final mouse = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(mouse.hover(center));
    await tester.sendEventToBinding(mouse.scroll(const Offset(0, -100)));
    await tester.pump();
    expect(painter(tester).zoom, greaterThan(QuarkGcodeViewer.zoomStep));

    await tester.tap(find.byKey(const ValueKey('gcode_viewer_reset')));
    await tester.pump();
    expect(painter(tester).zoom, 1);
    expect(painter(tester).pan, Offset.zero);
  });

  testWidgets('a drag moves the view', (tester) async {
    await pumpAt(tester, QuarkGcodeViewer(toolpath: toolpath));
    await tester.drag(find.byKey(canvas), const Offset(60, 40));
    await tester.pump(kDoubleTapTimeout);
    expect(painter(tester).pan, isNot(Offset.zero));
  });

  testWidgets('a new toolpath resets the view', (tester) async {
    await pumpAt(tester, QuarkGcodeViewer(toolpath: toolpath));
    await tester.tap(find.byKey(const ValueKey('gcode_viewer_zoom_in')));
    await tester.pump();
    await pumpAt(tester, QuarkGcodeViewer(toolpath: threeLayers()));
    expect(painter(tester).zoom, 1);
  });
}
