import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

void main() {
  Widget layout() => const QuarkDocumentLayout(
    pageColor: Colors.white,
    pageBorderColor: Colors.grey,
    toolbar: SizedBox(key: ValueKey('toolbar'), height: 40),
    findBar: SizedBox(key: ValueKey('find'), height: 40),
    statusBar: SizedBox(key: ValueKey('status'), height: 40),
    formatBar: SizedBox(key: ValueKey('format'), height: 56),
    page: SizedBox.expand(key: ValueKey('editor')),
  );

  testBothViewports('a phone drops the card and runs the page edge to edge', (
    tester,
    size,
  ) async {
    await pumpAt(tester, layout(), size: size);
    final compact = size == narrowViewport;

    final page = tester.getRect(
      find.byKey(const ValueKey('document_layout_page')),
    );
    final editor = tester.getRect(find.byKey(const ValueKey('editor')));
    final decoration =
        tester
                .widget<DecoratedBox>(
                  find.byKey(const ValueKey('document_layout_page')),
                )
                .decoration
            as BoxDecoration;

    if (compact) {
      expect(page.left, 0);
      expect(page.right, size.width);
      expect(editor.left, QuarkDocumentLayout.compactSidePadding);
      expect(size.width - editor.right, QuarkDocumentLayout.compactSidePadding);
      expect(decoration.border, isNull);
    } else {
      expect(page.width, lessThanOrEqualTo(QuarkDocumentLayout.maxPageWidth));
      expect(page.left, greaterThan(0));
      expect(decoration.border, isNotNull);
    }
    expect(tester.takeException(), isNull);
  });

  testBothViewports('each bar shows in the layout it belongs to', (
    tester,
    size,
  ) async {
    await pumpAt(tester, layout(), size: size);
    final compact = size == narrowViewport;

    expect(find.byKey(const ValueKey('find')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('toolbar')),
      compact ? findsNothing : findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('status')),
      compact ? findsNothing : findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('format')),
      compact ? findsOneWidget : findsNothing,
    );
    if (compact) {
      expect(
        tester.getRect(find.byKey(const ValueKey('format'))).bottom,
        size.height,
      );
    }
  });

  testBothViewports('the body size follows the layout', (tester, size) async {
    late double bodySize;
    await pumpAt(
      tester,
      Builder(
        builder: (context) {
          bodySize = QuarkDocumentLayout.bodyFontSizeOf(context);
          return const SizedBox.shrink();
        },
      ),
      size: size,
    );
    expect(
      bodySize,
      size == narrowViewport
          ? QuarkDocumentLayout.compactBodyFontSize
          : QuarkDocumentLayout.wideBodyFontSize,
    );
    expect(QuarkDocumentLayout.compactBodyFontSize, greaterThanOrEqualTo(16));
  });

  // #6046: on a short wide viewport (such as 678x466 landscape with toolbar,
  // find bar, and on-screen keyboard open), the status strip hides and vertical
  // card padding tightens so the editor keeps usable typing height.
  testWidgets('a short wide viewport yields card padding and status strip to '
      'keep editor height', (tester) async {
    await pumpAt(tester, layout(), size: const Size(678, 220));

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('toolbar')), findsOneWidget);
    expect(find.byKey(const ValueKey('find')), findsOneWidget);
    expect(find.byKey(const ValueKey('status')), findsNothing);
    expect(
      tester.getSize(find.byKey(const ValueKey('editor'))).height,
      greaterThanOrEqualTo(100),
    );
  });
}
