import 'dart:convert';

import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart'
    show CellAlign, DataCell, DataRow, DataTable;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// Material ships its own DataTable/DataRow/DataCell — this package's models
// win here.
import 'package:material_ui/material_ui.dart' hide DataCell, DataRow, DataTable;

import '../support/sheet.dart';

Finder _key(String key) => find.byKey(ValueKey(key));

Future<DataSheetController> _pumpResizeSheet(
  WidgetTester tester,
  Size size, {
  int rows = 40,
  int cols = 20,
  bool controlBar = false,
}) => pumpSheet(
  tester,
  table: gridTable(rows, cols),
  size: size,
  controlBar: controlBar,
);

/// A drag that moves past the touch slop before it counts, so the whole
/// [offset] reaches the handle.
Future<void> _drag(
  WidgetTester tester,
  Finder finder,
  Offset offset, {
  PointerDeviceKind kind = PointerDeviceKind.mouse,
}) async {
  final gesture = await tester.startGesture(
    tester.getCenter(finder),
    kind: kind,
  );
  const steps = 10;
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(offset / steps.toDouble());
    await tester.pump();
  }
  await gesture.up();
  // Let the handle's double-tap timer lapse.
  await tester.pump(kDoubleTapTimeout);
}

Future<void> _doubleTap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// #2691: pixel sizes, auto-fit and frozen panes on the controller, and the
/// layout keys a `.qsheet` tab saves them under.
void main() {
  group('fromTable normalizes saved sizes', () {
    test('pads missing widths and heights with the defaults', () {
      final c = DataSheetController.fromTable(
        gridTable(3, 3),
        columnWidths: [150],
        rowHeights: [60, 30],
      );
      addTearDown(c.dispose);
      expect(c.columnWidths, [150.0, 100.0, 100.0]);
      expect(c.rowHeights, [60.0, 30.0, 40.0]);
    });

    test('drops sizes past the last column and row', () {
      final c = DataSheetController.fromTable(
        gridTable(1, 2),
        columnWidths: [120, 80, 90, 70],
        rowHeights: [50, 50, 50],
      );
      addTearDown(c.dispose);
      expect(c.columnWidths, [120.0, 80.0]);
      expect(c.rowHeights, [50.0]);
    });

    test('replaces unusable sizes with the default or the minimum', () {
      final c = DataSheetController.fromTable(
        gridTable(2, 3),
        columnWidths: [double.nan, 2, double.infinity],
        rowHeights: [-5, double.nan],
      );
      addTearDown(c.dispose);
      expect(c.columnWidths, [100.0, 24.0, 100.0]);
      expect(c.rowHeights, [24.0, 40.0]);
    });

    test('migrates flex factors to pixel widths', () {
      final c = DataSheetController.fromTable(
        gridTable(1, 3),
        columnFlex: [1, 2, 3],
      );
      addTearDown(c.dispose);
      expect(c.columnWidths, [100.0, 200.0, 300.0]);
    });

    test('pixel widths win over flex factors', () {
      final c = DataSheetController.fromTable(
        gridTable(1, 2),
        columnWidths: [70, 80],
        columnFlex: [3, 3],
      );
      addTearDown(c.dispose);
      expect(c.columnWidths, [70.0, 80.0]);
    });
  });

  group('fromLayoutJson', () {
    test('a tab saved before sizes existed loads with defaults', () {
      final c = DataSheetController.fromLayoutJson(gridTable(2, 2), {
        'name': 'Sheet 1',
        'data': {'rows': []},
      });
      addTearDown(c.dispose);
      expect(c.columnWidths, [100.0, 100.0]);
      expect(c.rowHeights, [40.0, 40.0]);
      expect(c.frozenRows, 0);
      expect(c.frozenColumns, 0);
    });

    test('a tab saved before freezing existed keeps its sizes', () {
      final c = DataSheetController.fromLayoutJson(gridTable(2, 2), {
        'columnWidths': [120, 90.5],
        'rowHeights': [30, 50],
      });
      addTearDown(c.dispose);
      expect(c.columnWidths, [120.0, 90.5]);
      expect(c.rowHeights, [30.0, 50.0]);
      expect(c.frozenRows, 0);
    });

    test('a legacy columnFlex key becomes pixel widths', () {
      final c = DataSheetController.fromLayoutJson(gridTable(1, 2), {
        'columnFlex': [2, 1],
      });
      addTearDown(c.dispose);
      expect(c.columnWidths, [200.0, 100.0]);
    });

    test('malformed values fall back instead of throwing', () {
      final c = DataSheetController.fromLayoutJson(gridTable(2, 2), {
        'columnWidths': 'wide',
        'rowHeights': [null, 'tall'],
        'frozenRows': '1',
        'frozenColumns': 9,
      });
      addTearDown(c.dispose);
      expect(c.columnWidths, [100.0, 100.0]);
      expect(c.rowHeights, [40.0, 40.0]);
      expect(c.frozenRows, 0);
      expect(c.frozenColumns, 2, reason: 'clamped to the column count');
    });

    test('round-trips through layoutToJson', () {
      final a = DataSheetController.fromTable(gridTable(4, 3))
        ..setColumnWidth(1, 180)
        ..setRowHeight(2, 64)
        ..setFrozenRows(1)
        ..setFrozenColumns(2);
      addTearDown(a.dispose);
      final json = a.layoutToJson();
      expect(json['frozenRows'], 1);
      expect(json['frozenColumns'], 2);

      final b = DataSheetController.fromLayoutJson(gridTable(4, 3), json);
      addTearDown(b.dispose);
      expect(b.columnWidths, a.columnWidths);
      expect(b.rowHeights, a.rowHeights);
      expect(b.frozenRows, 1);
      expect(b.frozenColumns, 2);
    });
  });

  // #5892: Quark's Excel export writes these beside the formulas.
  test('resultsToJson says what each formula came to', () {
    final c = sheetOf([
      ['2', '=A1*2', '=A1>3', '=CONCAT("a","b")', '=A1/0', '=10^400'],
    ]);
    addTearDown(c.dispose);
    expect(jsonDecode(jsonEncode(c.resultsToJson())), [
      {'row': 0, 'col': 1, 'value': 4},
      {'row': 0, 'col': 2, 'value': false},
      {'row': 0, 'col': 3, 'value': 'ab'},
      {'row': 0, 'col': 4, 'error': '#DIV/0!'},
    ]);
  });

  group('freeze', () {
    test('clamps to the sheet and notifies', () {
      final c = DataSheetController.fromTable(gridTable(3, 2));
      addTearDown(c.dispose);
      var notified = 0;
      c.addListener(() => notified++);

      c.setFrozenRows(10);
      c.setFrozenColumns(-1);

      expect(c.frozenRows, 3);
      expect(c.frozenColumns, 0);
      expect(notified, 1, reason: 'an unchanged count does not notify');
    });

    test('can be undone', () {
      final c = DataSheetController.fromTable(gridTable(3, 2))
        ..setFrozenRows(1);
      addTearDown(c.dispose);
      c.undo();
      expect(c.frozenRows, 0);
      c.redo();
      expect(c.frozenRows, 1);
    });

    test('rows inserted or deleted inside the frozen band move its edge', () {
      final c = DataSheetController.fromTable(gridTable(5, 2))
        ..setFrozenRows(2);
      addTearDown(c.dispose);

      c.insertRowAt(1);
      expect(c.frozenRows, 3);
      c.insertRowAt(3);
      expect(c.frozenRows, 3, reason: 'inserted below the band');
      c.duplicateRow(0);
      expect(c.frozenRows, 4);
      c.deleteRowAt(0);
      expect(c.frozenRows, 3);
      c.deleteRowAt(4);
      expect(c.frozenRows, 3, reason: 'deleted below the band');
    });

    test(
      'columns inserted or deleted inside the frozen band move its edge',
      () {
        final c = DataSheetController.fromTable(gridTable(2, 4))
          ..setFrozenColumns(1);
        addTearDown(c.dispose);

        c.insertColumnAt(0);
        expect(c.frozenColumns, 2);
        c.duplicateColumn(1);
        expect(c.frozenColumns, 3);
        c.deleteColumnAt(2);
        expect(c.frozenColumns, 2);
        c.insertColumnAt(3);
        expect(c.frozenColumns, 2, reason: 'inserted right of the band');
      },
    );

    test('a CSV import keeps the freeze inside the new sheet', () {
      final c = DataSheetController.fromTable(gridTable(5, 5))
        ..setFrozenRows(4)
        ..setFrozenColumns(4);
      addTearDown(c.dispose);
      c.loadFromCsv('a,b\nc,d');
      expect(c.frozenRows, 2);
      expect(c.frozenColumns, 2);
    });
  });

  group('resize and auto-fit undo', () {
    test('a drag is one undo step however many updates it sends', () {
      final c = DataSheetController.fromTable(gridTable(1, 2));
      addTearDown(c.dispose);

      c.beginResize();
      c.setColumnWidth(0, 110);
      c.setColumnWidth(0, 130);
      c.setColumnWidth(0, 160);
      expect(c.canUndo, true);

      c.undo();
      expect(c.columnWidths[0], 100.0);
      expect(c.canUndo, false);
    });

    test('auto-fit can be undone', () {
      final c = DataSheetController.fromTable(
        DataTable([
          DataRow([DataCell('a much longer value than fits in 100px')]),
        ]),
      );
      addTearDown(c.dispose);

      c.autoSizeColumn(0);
      expect(c.columnWidths[0], greaterThan(100));
      c.undo();
      expect(c.columnWidths[0], 100.0);

      c.autoSizeRow(0);
      c.undo();
      expect(c.rowHeights[0], 40.0);
    });
  });

  // #4229: on a phone the grid's rows are tall enough to read and hit, text is
  // 15 px, numbers sit on the right, and cells are edited in a 48 px formula
  // bar rather than in place.
  group('phone layout', () {
    Future<DataSheetController> pump(
      WidgetTester tester, {
      required bool phone,
      List<double>? rowHeights,
    }) => pumpSheet(
      tester,
      table: tableOf([
        ['Rent', '1200'],
        ['Food', '12345678901234'],
      ]),
      size: phone ? narrow : wide,
      phoneLayout: phone,
      rowHeights: rowHeights,
    );

    Text cellText(WidgetTester tester, String text) =>
        tester.widget<Text>(find.text(text));

    testWidgets('a phone draws short saved rows at least 40 tall', (
      tester,
    ) async {
      final controller = await pump(tester, phone: true, rowHeights: [24, 60]);

      expect(tester.getSize(cellAt(0, 0)).height, 40);
      expect(tester.getSize(cellAt(1, 0)).height, 60);
      // The saved height is kept for a wider screen.
      expect(controller.rowHeights, [24, 60]);
    });

    testWidgets('a wide screen draws rows at their saved height', (
      tester,
    ) async {
      await pump(tester, phone: false, rowHeights: [24, 60]);

      expect(tester.getSize(cellAt(0, 0)).height, 24);
    });

    testWidgets('a phone shows 15 px text with numbers on the right', (
      tester,
    ) async {
      await pump(tester, phone: true);

      expect(cellText(tester, 'Rent').style?.fontSize, 15);
      expect(cellText(tester, 'Rent').textAlign, TextAlign.left);
      expect(cellText(tester, '1200').textAlign, TextAlign.right);
      expect(
        tester.getTopRight(find.text('1200')).dx,
        greaterThan(tester.getCenter(cellAt(0, 1)).dx),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a number too wide for its column shrinks to fit', (
      tester,
    ) async {
      await pump(tester, phone: true);

      final number = find.text('12345678901234');
      expect(
        find.ancestor(of: number, matching: find.byType(FittedBox)),
        findsOneWidget,
      );
      expect(
        tester.getRect(number).right,
        lessThanOrEqualTo(tester.getRect(cellAt(1, 1)).right),
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('a cell aligned left keeps its number on the left', (
      tester,
    ) async {
      final controller = await pump(tester, phone: true);
      controller.selection.setHighlighted(0, 1);
      controller.applyFormat(
        controller.selection.range!,
        (f) => f.withAlign(CellAlign.left),
      );
      // The formula bar would show the value too.
      controller.selection.clear();
      await tester.pump();

      expect(cellText(tester, '1200').textAlign, TextAlign.left);
    });

    testWidgets('a wide screen leaves numbers where they were', (tester) async {
      await pump(tester, phone: false);

      expect(cellText(tester, '1200').textAlign, TextAlign.left);
      expect(cellText(tester, '1200').style?.fontSize, isNull);
    });

    testWidgets('the formula bar is 48 tall and shows the selected cell', (
      tester,
    ) async {
      await pump(tester, phone: true);

      await tester.tap(cellAt(0, 1));
      await tester.pump();

      final nameBox = find.byKey(const ValueKey('data_sheet_name_box'));
      expect(tester.widget<Text>(nameBox).data, 'B1');
      expect(tester.widget<Text>(nameBox).style?.fontSize, 15);
      final field = find.byKey(const ValueKey('data_sheet_formula_field'));
      expect(tester.widget<TextField>(field).controller!.text, '1200');
      expect(tester.widget<TextField>(field).style?.fontSize, 15);
      expect(
        tester.getSize(find.byType(DataSheetFormulaBar)).height,
        greaterThanOrEqualTo(48),
      );
    });

    testWidgets('a phone edits a cell in the formula bar', (tester) async {
      final controller = await pump(tester, phone: true);

      await tester.tap(cellAt(0, 0));
      await tester.pump();
      await tester.tap(cellAt(0, 0));
      await tester.pumpAndSettle();

      final field = find.byKey(const ValueKey('data_sheet_formula_field'));
      expect(
        find.descendant(of: cellAt(0, 0), matching: find.byType(TextField)),
        findsNothing,
      );
      expect(tester.widget<TextField>(field).focusNode!.hasFocus, isTrue);

      await tester.enterText(field, 'Mortgage');
      await tester.pump();
      // The cell shows what is typed in the bar.
      expect(
        find.descendant(of: cellAt(0, 0), matching: find.text('Mortgage')),
        findsOneWidget,
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(controller.cellAt(0, 0).value, 'Mortgage');
      expect(controller.selection.hasActiveCell, isFalse);
    });

    testWidgets('a wide screen still edits in the cell', (tester) async {
      await pump(tester, phone: false);

      await tester.tap(cellAt(0, 0));
      await tester.pump();
      await tester.tap(cellAt(0, 0));
      await tester.pumpAndSettle();

      expect(
        find.descendant(of: cellAt(0, 0), matching: find.byType(TextField)),
        findsOneWidget,
      );
    });
  });

  group('resize and freeze widgets', () {
    const size = wide;

    group('resize', () {
      testWidgets('dragging a column edge resizes it as one undo step', (
        tester,
      ) async {
        final controller = await _pumpResizeSheet(tester, size);
        final before = tester.getSize(cellAt(0, 0)).width;

        await _drag(tester, _key('col_resize_0'), const Offset(60, 0));

        expect(controller.columnWidths[0], closeTo(before + 60, 1));
        expect(tester.getSize(cellAt(0, 0)).width, closeTo(before + 60, 1));
        controller.undo();
        await tester.pump();
        expect(controller.columnWidths[0], before);
      });

      testWidgets('dragging a row edge resizes it', (tester) async {
        final controller = await _pumpResizeSheet(tester, size);

        await _drag(tester, _key('row_resize_1'), const Offset(0, 30));

        expect(controller.rowHeights[1], closeTo(70, 1));
        expect(tester.getSize(cellAt(1, 0)).height, closeTo(70, 1));
      });

      testWidgets('double-clicking an edge fits the content', (tester) async {
        final controller = await _pumpResizeSheet(tester, size);
        controller.updateCell(
          2,
          1,
          DataCell('a value far too long for a hundred pixels'),
        );
        await tester.pump();

        await _doubleTap(tester, _key('col_resize_1'));

        expect(controller.columnWidths[1], greaterThan(150));
      });

      testWidgets('every handle has a tooltip', (tester) async {
        await _pumpResizeSheet(tester, size);
        expect(
          find.descendant(
            of: _key('col_resize_0'),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Tooltip &&
                  w.message == 'Drag to resize the column, double-click to fit',
            ),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: _key('row_resize_0'),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is Tooltip &&
                  w.message == 'Drag to resize the row, double-click to fit',
            ),
          ),
          findsOneWidget,
        );
      });
    });

    group('freeze widgets', () {
      testWidgets('frozen rows stay put while the body scrolls', (
        tester,
      ) async {
        final controller = await _pumpResizeSheet(tester, size);
        controller.setFrozenRows(1);
        await tester.pump();
        final frozenTop = tester.getTopLeft(cellAt(0, 1)).dy;
        final bodyTop = tester.getTopLeft(cellAt(8, 1)).dy;

        await tester.drag(cellAt(8, 1), const Offset(0, -200));
        await tester.pumpAndSettle();

        expect(tester.getTopLeft(cellAt(0, 1)).dy, frozenTop);
        expect(tester.getTopLeft(cellAt(8, 1)).dy, lessThan(bodyTop));
        expect(
          tester.getTopLeft(_key('row_num_9')).dy,
          tester.getTopLeft(cellAt(9, 1)).dy,
          reason: 'the row numbers scroll with the body',
        );
        expect(_key('frozen_rows_divider'), findsOneWidget);
        expect(_key('frozen_columns_divider'), findsNothing);
      });

      testWidgets('frozen columns stay put while the body scrolls sideways', (
        tester,
      ) async {
        final controller = await _pumpResizeSheet(tester, size);
        controller.setFrozenColumns(1);
        await tester.pump();
        final frozenLeft = tester.getTopLeft(cellAt(1, 0)).dx;
        final bodyLeft = tester.getTopLeft(cellAt(1, 2)).dx;

        await tester.drag(cellAt(1, 2), const Offset(-150, 0));
        await tester.pumpAndSettle();

        expect(tester.getTopLeft(cellAt(1, 0)).dx, frozenLeft);
        expect(tester.getTopLeft(cellAt(1, 2)).dx, lessThan(bodyLeft));
        expect(
          tester.getTopLeft(_key('col_header_2')).dx,
          tester.getTopLeft(cellAt(1, 2)).dx,
          reason: 'the column headers scroll with the body',
        );
        expect(_key('frozen_columns_divider'), findsOneWidget);
      });

      testWidgets('scrolling the frozen columns scrolls the body with them', (
        tester,
      ) async {
        final controller = await _pumpResizeSheet(tester, size);
        controller.setFrozenColumns(1);
        await tester.pump();

        await tester.drag(cellAt(5, 0), const Offset(0, -120));
        await tester.pumpAndSettle();

        expect(
          tester.getTopLeft(cellAt(5, 0)).dy,
          tester.getTopLeft(cellAt(5, 3)).dy,
        );
      });

      testWidgets('a mouse drag across the freeze line selects by cell', (
        tester,
      ) async {
        final controller = await _pumpResizeSheet(tester, size);
        controller
          ..setFrozenRows(1)
          ..setFrozenColumns(1);
        await tester.pump();
        await tester.drag(cellAt(6, 2), const Offset(-100, -150));
        await tester.pumpAndSettle();

        final gesture = await tester.startGesture(
          tester.getCenter(cellAt(0, 0)),
          kind: PointerDeviceKind.mouse,
        );
        await gesture.moveTo(tester.getCenter(cellAt(8, 3)));
        await tester.pump();
        await gesture.up();
        await tester.pump();

        expect(controller.selection.highlightedRow, 0);
        expect(controller.selection.highlightedCol, 0);
        expect(controller.selection.extentRow, 8);
        expect(controller.selection.extentCol, 3);
      });

      testWidgets('the freeze menu freezes rows up to the selection', (
        tester,
      ) async {
        final controller = await _pumpResizeSheet(
          tester,
          size,
          controlBar: true,
        );
        await tester.tap(cellAt(1, 1));
        await tester.pump();

        await tester.ensureVisible(_key('data_sheet_freeze'));
        await tester.tap(_key('data_sheet_freeze'));
        await tester.pumpAndSettle();
        await tester.tap(_key('freeze_rows_selection'));
        await tester.pumpAndSettle();
        expect(controller.frozenRows, 2);

        await tester.tap(_key('data_sheet_freeze'));
        await tester.pumpAndSettle();
        await tester.tap(_key('freeze_columns_1'));
        await tester.pumpAndSettle();
        expect(controller.frozenColumns, 1);

        expect(
          find.byWidgetPredicate(
            (w) => w is Tooltip && w.message == 'Freeze rows and columns',
          ),
          findsOneWidget,
        );
      });
    });

    for (final (name, viewport) in [('narrow', narrow), ('wide', wide)]) {
      testWidgets('a selected header grows a finger-sized handle ($name)', (
        tester,
      ) async {
        final controller = await _pumpResizeSheet(tester, viewport);
        expect(tester.getSize(_key('col_resize_1')).width, lessThan(24));

        await tester.tap(_key('col_header_1'));
        await tester.pump();
        expect(tester.getSize(_key('col_resize_1')).width, 24);

        await _drag(
          tester,
          _key('col_resize_1'),
          const Offset(50, 0),
          kind: PointerDeviceKind.touch,
        );
        expect(controller.columnWidths[1], closeTo(150, 1));

        await tester.tap(_key('row_num_3'));
        await tester.pumpAndSettle();
        expect(tester.getSize(_key('row_resize_3')).height, 24);
      });

      testWidgets('freezing more than fits leaves room to scroll ($name)', (
        tester,
      ) async {
        final controller = await _pumpResizeSheet(tester, viewport);
        controller
          ..setFrozenRows(40)
          ..setFrozenColumns(20);
        await tester.pump();

        expect(tester.takeException(), isNull);
        final divider = tester.getTopLeft(_key('frozen_rows_divider')).dy;
        final sheetBottom = tester.getBottomLeft(find.byType(DataSheet)).dy;
        expect(divider, lessThan(sheetBottom));
      });
    }
  });
}
