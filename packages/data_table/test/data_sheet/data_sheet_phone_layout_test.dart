import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart' show CellAlign;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide DataTable, DataRow, DataCell;

import '../support/sheet.dart';

/// #4229: on a phone the grid's rows are tall enough to read and hit, text is
/// 15 px, numbers sit on the right, and cells are edited in a 48 px formula
/// bar rather than in place.
void main() {
  Future<DataSheetController> pumpSheet(
    WidgetTester tester, {
    required bool phone,
    List<double>? rowHeights,
  }) async {
    setSheetSize(tester, phone ? narrow : wide);
    final table = tableOf([
      ['Rent', '1200'],
      ['Food', '12345678901234'],
    ]);
    final controller = DataSheetController.fromTable(
      table,
      rowHeights: rowHeights,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DataSheet(
            controller: controller,
            table: table,
            phoneLayout: phone,
          ),
        ),
      ),
    );
    return controller;
  }

  Text cellText(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text));

  testWidgets('a phone draws short saved rows at least 40 tall', (
    tester,
  ) async {
    final controller = await pumpSheet(
      tester,
      phone: true,
      rowHeights: [24, 60],
    );

    expect(tester.getSize(cellAt(0, 0)).height, 40);
    expect(tester.getSize(cellAt(1, 0)).height, 60);
    // The saved height is kept for a wider screen.
    expect(controller.rowHeights, [24, 60]);
  });

  testWidgets('a wide screen draws rows at their saved height', (tester) async {
    await pumpSheet(tester, phone: false, rowHeights: [24, 60]);

    expect(tester.getSize(cellAt(0, 0)).height, 24);
  });

  testWidgets('a phone shows 15 px text with numbers on the right', (
    tester,
  ) async {
    await pumpSheet(tester, phone: true);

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
    await pumpSheet(tester, phone: true);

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
    final controller = await pumpSheet(tester, phone: true);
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
    await pumpSheet(tester, phone: false);

    expect(cellText(tester, '1200').textAlign, TextAlign.left);
    expect(cellText(tester, '1200').style?.fontSize, isNull);
  });

  testWidgets('the formula bar is 48 tall and shows the selected cell', (
    tester,
  ) async {
    await pumpSheet(tester, phone: true);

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
    final controller = await pumpSheet(tester, phone: true);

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
    await pumpSheet(tester, phone: false);

    await tester.tap(cellAt(0, 0));
    await tester.pump();
    await tester.tap(cellAt(0, 0));
    await tester.pumpAndSettle();

    expect(
      find.descendant(of: cellAt(0, 0), matching: find.byType(TextField)),
      findsOneWidget,
    );
  });
}
