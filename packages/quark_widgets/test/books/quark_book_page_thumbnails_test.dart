import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../support/pump.dart';

/// Page thumbnails grid and Go to page controls (#4905): highlights the
/// current page, selects a thumbnail, validates 1..pageCount on Enter and Go,
/// survives narrow and wide viewports, uses theme tokens, and meets tap target
/// guidelines.
void main() {
  late List<int> selectedPages;
  late List<int> wentToPages;

  setUp(() {
    selectedPages = [];
    wentToPages = [];
  });

  Widget thumbnails({int pageCount = 12, int currentPage = 3}) => SizedBox(
    height: 480,
    child: QuarkBookPageThumbnails(
      pageCount: pageCount,
      currentPage: currentPage,
      thumbnailBuilder: (context, pageNumber) =>
          Center(child: Text('Preview $pageNumber')),
      onSelectPage: selectedPages.add,
      onGoToPage: wentToPages.add,
    ),
  );

  testBothViewports('highlights current page and selects a tapped thumbnail', (
    tester,
    size,
  ) async {
    await pumpAt(tester, thumbnails(currentPage: 2), size: size);
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel('Page 2, where you are now'), findsOneWidget);
    expect(find.bySemanticsLabel('Page 1'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('book_page_thumbnail_4')));
    await tester.pump();
    expect(selectedPages, [4]);
  });

  testWidgets('Go to page submits on Enter and Go button, validates range', (
    tester,
  ) async {
    await pumpAt(tester, thumbnails(pageCount: 10), size: narrowViewport);

    // Out-of-range shows validation error and does not navigate.
    await tester.enterText(
      find.byKey(const ValueKey('book_go_to_page_field')),
      '11',
    );
    await tester.tap(find.byKey(const ValueKey('book_go_to_page_submit')));
    await tester.pump();
    expect(wentToPages, isEmpty);
    expect(find.byKey(const ValueKey('book_go_to_page_error')), findsOneWidget);
    expect(find.text('Enter a page between 1 and 10.'), findsOneWidget);

    // Zero is also invalid.
    await tester.enterText(
      find.byKey(const ValueKey('book_go_to_page_field')),
      '0',
    );
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(wentToPages, isEmpty);
    expect(find.byKey(const ValueKey('book_go_to_page_error')), findsOneWidget);

    // Valid page via Go button.
    await tester.enterText(
      find.byKey(const ValueKey('book_go_to_page_field')),
      '7',
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('book_go_to_page_error')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('book_go_to_page_submit')));
    await tester.pump();
    expect(wentToPages, [7]);

    // Valid page via Enter / keyboard go action.
    await tester.enterText(
      find.byKey(const ValueKey('book_go_to_page_field')),
      '1',
    );
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pump();
    expect(wentToPages, [7, 1]);
  });

  testWidgets('zero pages shows empty state', (tester) async {
    await pumpAt(tester, thumbnails(pageCount: 0), size: narrowViewport);
    expect(
      find.byKey(const ValueKey('book_page_thumbnails_empty')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('book_go_to_page_field')), findsNothing);
  });

  for (final (label, brightness) in [
    ('dark', Brightness.dark),
    ('light', Brightness.light),
  ]) {
    testWidgets('$label theme renders without exception', (tester) async {
      await pumpAt(tester, thumbnails(), brightness: brightness);
      expect(tester.takeException(), isNull);
    });
  }

  testBothViewports('meets the tap target guidelines', (tester, size) async {
    await pumpAt(tester, thumbnails(), size: size);
    await expectTapTargetGuidelines(tester);
  });
}
