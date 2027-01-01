import 'package:data_table/src/data_sheet/control_bar.dart';
import 'package:data_table/src/data_sheet/data_sheet_controller.dart';
// Material ships its own DataTable/DataRow/DataCell — this package's models
// win here.
import 'package:material_ui/material_ui.dart' hide DataCell, DataRow, DataTable;
import 'package:flutter_test/flutter_test.dart';

import '../support/sheet.dart';

/// The toolbar has no separate append button, so the insert buttons have to
/// stay usable with nothing selected — otherwise a freshly opened sheet can't
/// be grown until the user clicks a cell.
void main() {
  Future<void> pumpBar(
    WidgetTester tester,
    DataSheetController controller, {
    VoidCallback? onDownload,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DataSheetControlBar(
            controller: controller,
            onDownload: onDownload,
          ),
        ),
      ),
    );
  }

  const download = ValueKey('data_sheet_download');

  testWidgets('the Excel export shows only when the host handles it', (
    tester,
  ) async {
    final controller = sheetOf([
      ['a'],
    ]);
    addTearDown(controller.dispose);

    await pumpBar(tester, controller);
    expect(find.byKey(download), findsNothing);

    var downloads = 0;
    await pumpBar(tester, controller, onDownload: () => downloads++);
    expect(find.byTooltip('Download'), findsOneWidget);
    await tester.ensureVisible(find.byKey(download));
    await tester.tap(find.byKey(download));
    expect(downloads, 1);
  });

  testWidgets('with other formats, Download is a menu naming the format', (
    tester,
  ) async {
    final controller = sheetOf([
      ['a'],
    ]);
    addTearDown(controller.dispose);
    final taps = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DataSheetControlBar(
            controller: controller,
            onDownload: () => taps.add('default'),
            downloadLabel: 'Download as Excel',
            onDownloadOtherFormats: () => taps.add('formats'),
          ),
        ),
      ),
    );

    expect(find.byTooltip('Download as Excel'), findsOneWidget);
    await tester.ensureVisible(find.byKey(download));
    await tester.tap(find.byKey(download));
    await tester.pumpAndSettle();
    expect(taps, isEmpty);
    await tester.tap(find.text('Other formats…'));
    await tester.pumpAndSettle();
    expect(taps, ['formats']);

    await tester.tap(find.byKey(download));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('data_sheet_download_default')));
    await tester.pumpAndSettle();
    expect(taps, ['formats', 'default']);
  });

  testWidgets('a screen reader can name every button (#5741)', (tester) async {
    final controller = sheetOf([
      ['a', 'b'],
      ['c', 'd'],
    ]);
    addTearDown(controller.dispose);
    controller.selection.setHighlighted(0, 0);

    await pumpBar(tester, controller, onDownload: () {});

    await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
  });

  testWidgets('with no selection, row inserts anchor to the sheet edges', (
    tester,
  ) async {
    final controller = sheetOf([
      ['a'],
      ['b'],
    ]);
    addTearDown(controller.dispose);

    await pumpBar(tester, controller);
    await tester.tap(find.byTooltip('Add row at end'));
    await tester.pump();

    expect(controller.rowCount, 3);
    expect(controller.cellAt(2, 0).value, '');
    expect(
      controller.cellAt(1, 0).value,
      'b',
      reason: 'appended, not inserted',
    );

    await tester.tap(find.byTooltip('Insert row at top'));
    await tester.pump();

    expect(controller.rowCount, 4);
    expect(controller.cellAt(1, 0).value, 'a');
  });

  testWidgets('with no selection, column inserts anchor to the sheet edges', (
    tester,
  ) async {
    final controller = sheetOf([
      ['a', 'b'],
    ]);
    addTearDown(controller.dispose);

    await pumpBar(tester, controller);
    await tester.tap(find.byTooltip('Add column at end'));
    await tester.pump();

    expect(controller.colCount, 3);
    expect(
      controller.cellAt(0, 1).value,
      'b',
      reason: 'appended, not inserted',
    );

    await tester.tap(find.byTooltip('Insert column at left'));
    await tester.pump();

    expect(controller.colCount, 4);
    expect(controller.cellAt(0, 1).value, 'a');
  });

  testWidgets('a selection restores the relative insert behavior', (
    tester,
  ) async {
    final controller = sheetOf([
      ['a'],
      ['b'],
      ['c'],
    ]);
    addTearDown(controller.dispose);

    await pumpBar(tester, controller);
    controller.selection.goTo(1, 0);
    await tester.pump();

    await tester.tap(find.byTooltip('Insert row before'));
    await tester.pump();

    expect(controller.rowCount, 4);
    expect(controller.cellAt(1, 0).value, '', reason: 'inserted above row "b"');
    expect(controller.cellAt(2, 0).value, 'b');
  });

  testWidgets('column inserts stay disabled while the sheet has no rows', (
    tester,
  ) async {
    final controller = sheetOf([]);
    addTearDown(controller.dispose);

    await pumpBar(tester, controller);

    // insertColumnAt is a no-op without a row to hold the cells.
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('Add column at end'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNull,
    );
    // Rows can still be added, which is what makes the sheet recoverable.
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.byTooltip('Add row at end'),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
  });
}
