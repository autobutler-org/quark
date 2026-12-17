import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Full-screen zoomable viewer for a picture from a book (#4877): zoom/pan
/// via InteractiveViewer, alt-text caption, close button and Escape, theme
/// tokens, and narrow/wide layouts.
void main() {
  late int closed;

  setUp(() => closed = 0);

  Widget viewer({String caption = 'A map of Treasure Island.'}) =>
      QuarkBookPictureViewer(
        caption: caption,
        onClose: () => closed++,
        child: const SizedBox(
          key: ValueKey('picture'),
          width: 240,
          height: 160,
          child: ColoredBox(color: Colors.grey),
        ),
      );

  testBothViewports('shows the picture and its alt-text caption cleanly', (
    tester,
    size,
  ) async {
    await pumpAt(tester, viewer(), size: size);

    expect(find.byKey(const ValueKey('book_picture_viewer')), findsOneWidget);
    expect(find.byKey(const ValueKey('book_picture_close')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('book_picture_interactive')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('book_picture_caption')), findsOneWidget);
    expect(find.text('A map of Treasure Island.'), findsOneWidget);
    expect(find.byKey(const ValueKey('picture')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('omits the caption strip when alt text is empty', (tester) async {
    await pumpAt(tester, viewer(caption: '   '), size: narrowViewport);

    expect(find.byKey(const ValueKey('book_picture_caption')), findsNothing);
    expect(find.byKey(const ValueKey('picture')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testBothViewports('bounds a long caption without overflowing', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      viewer(
        caption: 'Detailed description of the engraved frontispiece. ' * 20,
      ),
      size: size,
    );

    final captionRect = tester.getRect(
      find.byKey(const ValueKey('book_picture_caption')),
    );
    expect(
      captionRect.height,
      lessThanOrEqualTo(
        size.height * QuarkBookPictureViewer.maxCaptionHeightFactor + 2,
      ),
    );
    expect(tester.takeException(), isNull);
  });

  testLargeText('survives 200% text scale without overflow', (
    tester,
    size,
  ) async {
    await pumpAt(
      tester,
      viewer(
        caption: 'Detailed description of the engraved frontispiece. ' * 10,
      ),
      size: size,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('Close button and Escape call onClose', (tester) async {
    await pumpAt(tester, viewer(), size: narrowViewport);

    await tester.tap(find.byKey(const ValueKey('book_picture_close')));
    expect(closed, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(closed, 2);
  });

  testWidgets('double-tap zooms in and double-tap again resets to 1x', (
    tester,
  ) async {
    await pumpAt(tester, viewer(), size: wideViewport);

    final interactive = find.byKey(const ValueKey('book_picture_interactive'));
    final center = tester.getCenter(interactive);
    InteractiveViewer widget() => tester.widget<InteractiveViewer>(interactive);

    expect(widget().transformationController!.value.getMaxScaleOnAxis(), 1.0);

    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(
      widget().transformationController!.value.getMaxScaleOnAxis(),
      closeTo(QuarkBookPictureViewer.doubleTapScale, 0.01),
    );

    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(
      widget().transformationController!.value.getMaxScaleOnAxis(),
      closeTo(1.0, 0.01),
    );
  });

  testWidgets('does not dim the picture widget', (tester) async {
    await pumpAt(tester, viewer(), brightness: Brightness.dark);
    final opacities = tester.widgetList<Opacity>(
      find.ancestor(
        of: find.byKey(const ValueKey('picture')),
        matching: find.byType(Opacity),
      ),
    );
    expect(opacities.every((o) => o.opacity == 1.0), isTrue);
  });

  for (final (label, brightness, tokens) in [
    ('dark', Brightness.dark, QuarkTokens.dark),
    ('light', Brightness.light, QuarkTokens.light),
  ]) {
    testWidgets('$label: backdrop comes from the theme tokens', (tester) async {
      await pumpAt(tester, viewer(), brightness: brightness);

      final box = tester.widget<ColoredBox>(
        find.byKey(const ValueKey('book_picture_viewer')),
      );
      expect(box.color, tokens.background);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('every icon-only button carries a tooltip', (tester) async {
    await pumpAt(tester, viewer(), size: narrowViewport);
    for (final button in tester.widgetList<IconButton>(
      find.byType(IconButton),
    )) {
      expect(button.tooltip, isNotNull);
    }
  });

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, viewer(), size: size);
    await expectTapTargetGuidelines(tester);
  });
}
