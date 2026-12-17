import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_slides/src/canvas/slide_background_view.dart';

import '../support/canvas_harness.dart';

/// A title-layout slide `s` in [theme]: the title placeholder `title`
/// holding "Agenda", the subtitle `sub` left empty, and an accent-filled
/// rectangle `box`.
Presentation themedDeck(SlideTheme? theme) {
  final size = SlideSize.widescreen;
  final layout = SlideLayout.title;
  return Presentation(
    theme: theme,
    slides: [
      Slide(
        id: 's',
        layoutId: layout.id,
        elements: [
          layout
              .placeholder('title')!
              .emptyBox('title', size)
              .copyWith(
                paragraphs: [
                  TextParagraph.plain(
                    'Agenda',
                    alignment: TextAlignment.center,
                  ),
                ],
              ),
          layout.placeholder('subtitle')!.emptyBox('sub', size),
          ShapeElement(
            id: 'box',
            frame: ElementFrame(x: 100, y: 100, width: 200, height: 200),
            fill: const SlideColor.theme(ThemeColor.accent1),
          ),
        ],
      ),
    ],
  );
}

/// The color the slide's background is painted.
Color backgroundColor(WidgetTester tester) => tester
    .widget<ColoredBox>(
      find.descendant(
        of: find.byType(SlideBackgroundView),
        matching: find.byType(ColoredBox),
      ),
    )
    .color;

/// The render object painting the element [id]'s shape.
RenderObject shapeOf(WidgetTester tester, String id) => tester.renderObject(
  find.descendant(of: elementKey(id), matching: find.byType(CustomPaint)),
);

/// The root text style of the element [id]'s first paragraph.
TextStyle textStyleOf(WidgetTester tester, String id) => tester
    .renderObject<RenderParagraph>(
      find
          .descendant(of: elementKey(id), matching: find.byType(RichText))
          .first,
    )
    .text
    .style!;

void main() {
  group('a themed deck', () {
    testWidgets('paints role colors and text styles from its theme', (
      tester,
    ) async {
      final theme = SlideThemes.warm;
      await pumpCanvas(tester, SlideDocumentNotifier(themedDeck(theme)));
      expect(
        backgroundColor(tester),
        Color(theme.colors[ThemeColor.background]),
      );
      expect(
        shapeOf(tester, 'box'),
        paints..path(color: Color(theme.colors[ThemeColor.accent1])),
      );
      final title = textStyleOf(tester, 'title');
      expect(title.fontSize, theme.title.fontSize);
      expect(title.fontFamily, theme.fontOf(theme.title));
      expect(title.color, Color(theme.colors[ThemeColor.text]));
    });

    testWidgets('restyles in place when the theme changes', (tester) async {
      final light = SlideThemes.light;
      final dark = SlideThemes.dark;
      final doc = SlideDocumentNotifier(themedDeck(light));
      await pumpCanvas(tester, doc);
      expect(
        backgroundColor(tester),
        Color(light.colors[ThemeColor.background]),
      );
      doc.controller.setTheme(dark);
      await tester.pump();
      expect(
        backgroundColor(tester),
        Color(dark.colors[ThemeColor.background]),
      );
      expect(
        shapeOf(tester, 'box'),
        paints..path(color: Color(dark.colors[ThemeColor.accent1])),
      );
      expect(
        textStyleOf(tester, 'title').color,
        Color(dark.colors[ThemeColor.text]),
      );
      doc.controller.undo();
      await tester.pump();
      expect(
        backgroundColor(tester),
        Color(light.colors[ThemeColor.background]),
      );
    });

    testWidgets('placeholders announce their role', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpCanvas(
        tester,
        SlideDocumentNotifier(themedDeck(SlideThemes.cool)),
      );
      expect(find.bySemanticsLabel('Title: Agenda'), findsOne);
      expect(
        find.bySemanticsLabel('Subtitle placeholder: Click to add subtitle'),
        findsOne,
      );
      expect(find.bySemanticsLabel('Rectangle shape'), findsOne);
      semantics.dispose();
    });
  });

  group('a deck without a theme', () {
    testWidgets('draws in the light theme under any app theme', (tester) async {
      tester.view.physicalSize = wideViewport;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final document = SlideDocumentNotifier(themedDeck(null));
      final light = SlideThemes.light;
      for (final app in [
        ThemeData(colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal)),
        ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.pink,
            brightness: Brightness.dark,
          ),
        ),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: app,
            home: Scaffold(
              body: SlideCanvas(document: document, slideId: 's'),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          backgroundColor(tester),
          Color(light.colors[ThemeColor.background]),
        );
        expect(
          shapeOf(tester, 'box'),
          paints..path(color: Color(light.colors[ThemeColor.accent1])),
        );
        expect(textStyleOf(tester, 'title').fontSize, light.title.fontSize);
        expect(
          textStyleOf(tester, 'title').color,
          Color(light.colors[ThemeColor.text]),
        );
      }
    });
  });

  group('read-only', () {
    testWidgets('draws in the theme it is given', (tester) async {
      final deck = themedDeck(null);
      final dark = SlideThemes.dark;
      await pumpReadOnly(tester, deck.slides.single, deck.size, theme: dark);
      expect(tester.takeException(), isNull);
      expect(
        backgroundColor(tester),
        Color(dark.colors[ThemeColor.background]),
      );
      expect(
        shapeOf(tester, 'box'),
        paints..path(color: Color(dark.colors[ThemeColor.accent1])),
      );
    });
  });
}
