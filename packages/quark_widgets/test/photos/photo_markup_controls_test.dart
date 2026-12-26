import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  Widget build({
    PhotoMarkupTool tool = PhotoMarkupTool.pen,
    Color color = const Color(0xFFE53935),
    ValueChanged<PhotoMarkupTool>? onTool,
    ValueChanged<Color>? onColor,
    ValueChanged<double>? onWidth,
    ValueChanged<double>? onTextSize,
    VoidCallback? onUndo,
    VoidCallback? onRedo,
    bool hasSignature = false,
    VoidCallback? onDrawSignature,
  }) => SingleChildScrollView(
    child: PhotoMarkupControls(
      tool: tool,
      color: color,
      width: PhotoMarkupMark.defaultWidth,
      onToolChanged: onTool ?? (_) {},
      onColorChanged: onColor ?? (_) {},
      onWidthChanged: onWidth ?? (_) {},
      onTextSizeChanged: onTextSize ?? (_) {},
      onUndo: onUndo,
      onRedo: onRedo,
      hasSignature: hasSignature,
      onDrawSignature: onDrawSignature,
    ),
  );

  testBothViewports('shows every tool, color and the width without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(tester, build(), size: size);
    for (final t in PhotoMarkupTool.values) {
      expect(find.byKey(ValueKey('photo_markup_tool_${t.name}')), findsOne);
    }
    for (var i = 0; i < PhotoMarkupMark.palette.length; i++) {
      expect(find.byKey(ValueKey('photo_markup_color_$i')), findsOne);
    }
    expect(find.byKey(const ValueKey('photo_markup_width')), findsOne);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('keeps the tools, the colors and the footer to one line '
      'each', (tester, size) async {
    await pumpAt(tester, build(onUndo: () {}), size: size);
    double top(String key) => tester.getTopLeft(find.byKey(ValueKey(key))).dy;
    final tools = {
      for (final t in PhotoMarkupTool.values)
        top('photo_markup_tool_${t.name}'),
    };
    final colors = {
      for (var i = 0; i < PhotoMarkupMark.palette.length; i++)
        top('photo_markup_color_$i'),
    };
    expect(tools, hasLength(1));
    expect(colors, hasLength(1));
    expect(top('photo_markup_undo'), top('photo_markup_redo'));
    final last = find.byKey(
      ValueKey('photo_markup_color_${PhotoMarkupMark.palette.length - 1}'),
    );
    expect(tester.getBottomRight(last).dx, lessThanOrEqualTo(size.width));
    final slider = tester.getRect(
      find.byKey(const ValueKey('photo_markup_width')),
    );
    final label = tester.getRect(find.text('Width'));
    expect(label.center.dy, closeTo(slider.center.dy, 1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the tools scroll sideways on a phone to reach the last one', (
    tester,
  ) async {
    final tools = <PhotoMarkupTool>[];
    await pumpAt(tester, build(onTool: tools.add), size: narrowViewport);
    final eraser = find.byKey(const ValueKey('photo_markup_tool_eraser'));
    expect(tester.getTopRight(eraser).dx, greaterThan(narrowViewport.width));
    await tester.ensureVisible(eraser);
    await tester.pumpAndSettle();
    await tester.tap(eraser);
    expect(tools, [PhotoMarkupTool.eraser]);
  });

  testWidgets('picking a tool and a color calls back', (tester) async {
    final tools = <PhotoMarkupTool>[];
    final colors = <Color>[];
    await pumpAt(tester, build(onTool: tools.add, onColor: colors.add));
    await tester.tap(find.byKey(const ValueKey('photo_markup_tool_arrow')));
    await tester.tap(find.byKey(const ValueKey('photo_markup_color_3')));
    expect(tools, [PhotoMarkupTool.arrow]);
    expect(colors, [PhotoMarkupMark.palette[3]]);
  });

  testWidgets('the width slider calls back within its range', (tester) async {
    final widths = <double>[];
    await pumpAt(tester, build(onWidth: widths.add));
    await tester.tap(find.byKey(const ValueKey('photo_markup_width')));
    expect(widths, isNotEmpty);
    expect(
      widths.last,
      inInclusiveRange(PhotoMarkupMark.minWidth, PhotoMarkupMark.maxWidth),
    );
  });

  testWidgets('the eraser hides color and width and says how it works', (
    tester,
  ) async {
    await pumpAt(tester, build(tool: PhotoMarkupTool.eraser));
    expect(find.byKey(const ValueKey('photo_markup_color_0')), findsNothing);
    expect(find.byKey(const ValueKey('photo_markup_width')), findsNothing);
    expect(find.text('Tap or drag over a mark to erase it.'), findsOne);
  });

  testBothViewports('the text tool sizes text in place of the width', (
    tester,
    size,
  ) async {
    final sizes = <double>[];
    await pumpAt(
      tester,
      build(tool: PhotoMarkupTool.text, onTextSize: sizes.add),
      size: size,
    );
    expect(find.byKey(const ValueKey('photo_markup_width')), findsNothing);
    expect(find.byKey(const ValueKey('photo_markup_color_0')), findsOne);
    expect(
      find.text(
        'Tap the photo to add text. Tap a box to change it, or drag it to '
        'move it.',
      ),
      findsOne,
    );
    await tester.tap(find.byKey(const ValueKey('photo_markup_text_size')));
    expect(sizes, isNotEmpty);
    expect(
      sizes.last,
      inInclusiveRange(
        PhotoMarkupMark.minTextSize,
        PhotoMarkupMark.maxTextSize,
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('undo and redo are disabled without a callback', (tester) async {
    var undone = 0;
    await pumpAt(tester, build(onUndo: () => undone++));
    await tester.tap(find.byKey(const ValueKey('photo_markup_undo')));
    expect(undone, 1);
    final redo = tester.widget<QuarkBarIconButton>(
      find.byKey(const ValueKey('photo_markup_redo')),
    );
    expect(redo.onPressed, isNull);
  });

  const draw = ValueKey('photo_markup_signature_draw');

  testBothViewports('the signature takes a color but no width, and offers '
      'to draw one', (tester, size) async {
    var opened = 0;
    await pumpAt(
      tester,
      build(tool: PhotoMarkupTool.signature, onDrawSignature: () => opened++),
      size: size,
    );
    expect(find.byKey(const ValueKey('photo_markup_color_0')), findsOne);
    expect(find.byKey(const ValueKey('photo_markup_width')), findsNothing);
    expect(
      find.text('Draw your signature once, then place it on any photo.'),
      findsOne,
    );
    expect(find.text('Draw signature'), findsOne);
    await tester.tap(find.byKey(draw));
    expect(opened, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a saved signature can be changed and says how to place it', (
    tester,
  ) async {
    await pumpAt(
      tester,
      build(
        tool: PhotoMarkupTool.signature,
        hasSignature: true,
        onDrawSignature: () {},
      ),
    );
    expect(find.text('Change signature'), findsOne);
    expect(
      find.text('Tap the photo to place your signature, or drag to size it.'),
      findsOne,
    );
  });

  testWidgets('the signature button shows only with the signature tool', (
    tester,
  ) async {
    await pumpAt(tester, build(onDrawSignature: () {}));
    expect(find.byKey(draw), findsNothing);
  });
}
