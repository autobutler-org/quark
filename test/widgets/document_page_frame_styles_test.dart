import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_quill/flutter_quill.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/widgets/document_editor/document_page_frame.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A block style the page leaves null does not fall back to its `paragraph`
/// style — flutter_quill substitutes its own 16px/1.15 default in the ambient
/// theme's color, which is why a list item used to render bigger and in a
/// different color than the body text beside it (#1748).
void main() {
  Future<void> pumpFrame(
    WidgetTester tester,
    Document document, {
    bool darkPage = false,
    QuarkThemeColor themeColor = QuarkThemeColor.classic,
  }) async {
    final controller = QuillController(
      document: document,
      selection: const TextSelection.collapsed(offset: 0),
    );
    final focus = FocusNode();
    final scroll = ScrollController();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    addTearDown(scroll.dispose);

    await tester.pumpWidget(
      MaterialApp(
        // Deliberately not the page's own theme: the page picks its own
        // ColorScheme, so anything leaking in from here is the bug.
        theme: ThemeData(
          textTheme: const TextTheme(bodyMedium: TextStyle(fontSize: 42)),
        ),
        localizationsDelegates:
            FlutterQuillLocalizations.localizationsDelegates,
        home: Scaffold(
          body: DocumentPageFrame(
            controller: controller,
            editorFocus: focus,
            scrollController: scroll,
            darkPage: darkPage,
            themeColor: themeColor,
            isReadOnly: false,
            onTap: () {},
            onKeyPressed: (_, _) => null,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  TextStyle styleOfLine(WidgetTester tester, String text) {
    final rich = tester
        .widgetList<RichText>(find.byType(RichText))
        .firstWhere((w) => w.text.toPlainText() == text);
    return rich.text.style!;
  }

  void expectMatchesBodyText(WidgetTester tester) {
    final body = styleOfLine(tester, 'body');
    final item = styleOfLine(tester, 'item');

    expect(item.fontSize, body.fontSize);
    expect(item.height, body.height);
    expect(item.color, body.color);
  }

  testWidgets('a bulleted list item is styled like body text', (tester) async {
    await pumpFrame(
      tester,
      Document.fromJson([
        {'insert': 'body\n'},
        {'insert': 'item'},
        {
          'insert': '\n',
          'attributes': {'list': 'bullet'},
        },
      ]),
    );

    expectMatchesBodyText(tester);
  });

  testWidgets('an ordered list item is styled like body text', (tester) async {
    await pumpFrame(
      tester,
      Document.fromJson([
        {'insert': 'body\n'},
        {'insert': 'item'},
        {
          'insert': '\n',
          'attributes': {'list': 'ordered'},
        },
      ]),
    );

    expectMatchesBodyText(tester);
  });

  /// Where [text]'s alphabetic baseline sits on screen.
  double baselineOf(WidgetTester tester, String text) {
    final paragraph = tester
        .renderObjectList<RenderParagraph>(find.byType(RichText))
        .firstWhere((p) => p.text.toPlainText() == text);
    // The public getter only answers during the parent's layout.
    // ignore: invalid_use_of_protected_member
    final baseline = paragraph.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    return paragraph.localToGlobal(Offset(0, baseline)).dy;
  }

  // flutter_quill draws a list marker as its own `Text` pinned to the top of
  // the line. The `Text` picked up the theme's `even` leading distribution
  // while the item's `RichText` used the engine's `proportional` one, so at
  // the page's 1.7 line height the marker sat above the item text's baseline
  // (#2432).
  for (final (list, marker) in [('ordered', '1.'), ('bullet', '•')]) {
    testWidgets('a $list marker sits on the item text baseline', (
      tester,
    ) async {
      await pumpFrame(
        tester,
        Document.fromJson([
          {'insert': 'item'},
          {
            'insert': '\n',
            'attributes': {'list': list},
          },
        ]),
      );

      expect(
        baselineOf(tester, marker),
        moreOrLessEquals(baselineOf(tester, 'item'), epsilon: 0.5),
      );
    });
  }

  // The page built its palette from `QuarkTheme.dark()` and `.light()` with
  // no theme color, so under any color but classic it kept classic's fill and
  // border while the chrome around it changed (#2786).
  for (final themeColor in [QuarkThemeColor.pink, QuarkThemeColor.lime]) {
    for (final darkPage in [false, true]) {
      testWidgets('the page wears ${themeColor.storageValue} '
          '(darkPage: $darkPage)', (tester) async {
        await pumpFrame(
          tester,
          Document(),
          darkPage: darkPage,
          themeColor: themeColor,
        );

        final scheme =
            (darkPage
                    ? QuarkTheme.dark(themeColor: themeColor)
                    : QuarkTheme.light(themeColor: themeColor))
                .colorScheme;
        // The page's surface is painted by QuarkDocumentLayout (#4228) from
        // this scheme; the frame draws the text in it.
        final pageScheme = DocumentPageFrame.pageScheme(
          darkPage: darkPage,
          themeColor: themeColor,
        );
        expect(pageScheme.surface, scheme.surface);
        expect(pageScheme.outline, scheme.outline);
        expect(
          tester
              .widget<QuillEditor>(find.byType(QuillEditor))
              .config
              .customStyles!
              .paragraph!
              .style
              .color,
          scheme.onSurface,
        );
        expect(
          tester
              .widget<QuillEditor>(find.byType(QuillEditor))
              .config
              .customStyles!
              .code!
              .decoration!
              .color,
          scheme.surfaceContainerHighest,
        );
      });
    }
  }

  // WCAG 2 contrast ratio; 4.5 is the AA floor for normal-size text.
  double contrast(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    return (max(la, lb) + 0.05) / (min(la, lb) + 0.05);
  }

  // Code text used to be drawn in `secondary`, which Quark maps to the sidebar
  // *fill*, so it nearly vanished into the code background (#1884).
  for (final darkPage in [false, true]) {
    testWidgets('code text is readable on its background '
        '(darkPage: $darkPage)', (tester) async {
      await pumpFrame(tester, Document(), darkPage: darkPage);

      final styles = tester
          .widget<QuillEditor>(find.byType(QuillEditor))
          .config
          .customStyles!;
      final block = styles.code!;
      final inline = styles.inlineCode!;

      expect(
        contrast(block.style.color!, block.decoration!.color!),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        contrast(inline.style.color!, inline.backgroundColor!),
        greaterThanOrEqualTo(4.5),
      );
    });
  }

  RenderParagraph paragraphOf(WidgetTester tester, String text) => tester
      .renderObjectList<RenderParagraph>(find.byType(RichText))
      .firstWhere((p) => p.text.toPlainText() == text);

  Rect boundsOfLine(WidgetTester tester, String text) {
    final paragraph = paragraphOf(tester, text);
    final topLeft = paragraph.localToGlobal(Offset.zero);
    return topLeft & paragraph.size;
  }

  // Converted documents carry no explicit paragraph spacing; the editor gives
  // paragraphs and aligned blocks the same bottom gap as QuarkDocumentView
  // so converted text does not run together (#6084).
  testWidgets('paragraphs and aligned lines keep visible bottom spacing', (
    tester,
  ) async {
    await pumpFrame(
      tester,
      Document.fromJson([
        {'insert': 'Title'},
        {
          'insert': '\n',
          'attributes': {'align': 'center'},
        },
        {'insert': 'Date'},
        {
          'insert': '\n',
          'attributes': {'align': 'center'},
        },
        {'insert': 'First paragraph\nSecond paragraph\n'},
      ]),
    );

    final styles = tester
        .widget<QuillEditor>(find.byType(QuillEditor))
        .config
        .customStyles!;
    final expectedGap = QuarkTokens.dark.spacingMd;
    expect(styles.paragraph!.verticalSpacing.bottom, expectedGap);
    expect(styles.align!.verticalSpacing.bottom, expectedGap);
    expect(styles.align!.lineSpacing.bottom, expectedGap);

    final title = boundsOfLine(tester, 'Title');
    final date = boundsOfLine(tester, 'Date');
    final first = boundsOfLine(tester, 'First paragraph');
    final second = boundsOfLine(tester, 'Second paragraph');

    expect(date.top - title.bottom, moreOrLessEquals(expectedGap, epsilon: 1));
    expect(first.top - date.bottom, moreOrLessEquals(expectedGap, epsilon: 1));
    expect(
      second.top - first.bottom,
      moreOrLessEquals(expectedGap, epsilon: 1),
    );
  });

  testWidgets('aligned headings keep both heading styling and text alignment', (
    tester,
  ) async {
    await pumpFrame(
      tester,
      Document.fromJson([
        {'insert': 'Centered heading'},
        {
          'insert': '\n',
          'attributes': {'header': 1, 'align': 'center'},
        },
        {'insert': 'Right heading'},
        {
          'insert': '\n',
          'attributes': {'header': 2, 'align': 'right'},
        },
        {'insert': 'Body\n'},
      ]),
    );

    final centered = paragraphOf(tester, 'Centered heading');
    final right = paragraphOf(tester, 'Right heading');
    final body = styleOfLine(tester, 'Body');

    expect(centered.textAlign, TextAlign.center);
    expect(
      styleOfLine(tester, 'Centered heading').fontSize,
      greaterThan(body.fontSize!),
    );
    expect(right.textAlign, TextAlign.end);
    expect(
      styleOfLine(tester, 'Right heading').fontSize,
      greaterThan(body.fontSize!),
    );
  });
}
