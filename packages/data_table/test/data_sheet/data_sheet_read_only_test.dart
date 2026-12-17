import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide DataTable, DataRow, DataCell;

import '../support/sheet.dart';

/// Read-only mode on [DataSheet] (#3272): selection, keyboard navigation, and
/// copy continue to work while every cell edit, mutating shortcut, and
/// formula-bar edit is blocked and invokes no change callbacks.
void main() {
  Future<
    ({
      DataTable table,
      DataSheetController controller,
      List<String> copied,
      List<String> callbacks,
    })
  >
  pumpReadOnlySheet(
    WidgetTester tester, {
    List<List<String>>? values,
    bool showFormulaBar = true,
    bool phoneLayout = false,
    String clipboardReadValue = 'PASTED',
    Size size = wide,
  }) async {
    setSheetSize(tester, size);
    final table = tableOf(
      values ??
          const [
            ['Name', 'Amount', 'Notes'],
            ['Rent', '1200', 'Monthly'],
            ['Food', '450', 'Groceries'],
          ],
    );
    final controller = DataSheetController.fromTable(table);
    addTearDown(controller.dispose);
    final copied = <String>[];
    final callbacks = <String>[];
    final clipboard = DataSheetClipboard(
      read: () async => clipboardReadValue,
      write: (text) async => copied.add(text),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DataSheet(
            table: table,
            controller: controller,
            readOnly: true,
            showFormulaBar: showFormulaBar,
            phoneLayout: phoneLayout,
            clipboard: clipboard,
            beforeCellValueChanged: (value, r, c) {
              callbacks.add('before:$r,$c=$value');
              return true;
            },
            afterCellValueChanged: (value, r, c, accepted) {
              callbacks.add('after:$r,$c=$value:$accepted');
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (
      table: table,
      controller: controller,
      copied: copied,
      callbacks: callbacks,
    );
  }

  test('DataSheet.unnamed accepts readOnly and defaults to false', () {
    expect(DataSheet.unnamed().readOnly, isFalse);
    expect(DataSheet.unnamed(readOnly: true).readOnly, isTrue);
  });

  testWidgets('tapping a cell selects it; tapping again does not edit', (
    tester,
  ) async {
    final s = await pumpReadOnlySheet(tester);

    await tester.tap(cellAt(1, 0));
    await tester.pump();
    expect(s.controller.selection.highlightedRow, 1);
    expect(s.controller.selection.highlightedCol, 0);
    expect(s.controller.selection.hasActiveCell, isFalse);

    // Second tap on the highlighted cell would enter edit mode in an editable
    // sheet; in read-only mode it stays highlighted without opening an editor.
    await tester.tap(cellAt(1, 0));
    await tester.pump();
    expect(s.controller.selection.highlightedRow, 1);
    expect(s.controller.selection.highlightedCol, 0);
    expect(s.controller.selection.hasActiveCell, isFalse);
    expect(s.callbacks, isEmpty);
  });

  testWidgets(
    'typing, Enter, F2, and Delete do not edit or invoke change callbacks',
    (tester) async {
      final s = await pumpReadOnlySheet(tester);

      await tester.tap(cellAt(1, 0));
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.f2);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pump();

      expect(s.controller.selection.hasActiveCell, isFalse);
      expect(s.controller.cellAt(1, 0).value, 'Rent');
      expect(s.callbacks, isEmpty);
    },
  );

  testWidgets(
    'paste, cut, fill, undo/redo, and row/column shortcuts do nothing',
    (tester) async {
      final s = await pumpReadOnlySheet(tester);

      await tester.tap(cellAt(1, 0));
      await tester.pump();
      // Extend selection to (2, 1) so fill down/right and clear have a range.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      Future<void> ctrl(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
      }

      await ctrl(LogicalKeyboardKey.keyV); // paste
      await ctrl(LogicalKeyboardKey.keyX); // cut
      await ctrl(LogicalKeyboardKey.keyD); // fill down
      await ctrl(LogicalKeyboardKey.keyR); // fill right
      await ctrl(LogicalKeyboardKey.keyZ); // undo
      await ctrl(LogicalKeyboardKey.keyY); // redo

      // Insert / delete row & column (Ctrl+Shift+Plus / Minus / Alt variants).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(s.controller.rowCount, 3);
      expect(s.controller.colCount, 3);
      expect(s.controller.cellAt(1, 0).value, 'Rent');
      expect(s.controller.cellAt(1, 1).value, '1200');
      expect(s.controller.cellAt(2, 0).value, 'Food');
      expect(s.controller.cellAt(2, 1).value, '450');
      expect(s.copied, isEmpty);
      expect(s.callbacks, isEmpty);
    },
  );

  testWidgets('selection, navigation, and copy work in read-only mode', (
    tester,
  ) async {
    final s = await pumpReadOnlySheet(tester);

    await tester.tap(cellAt(1, 0));
    await tester.pump();

    // Arrow navigation.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(s.controller.selection.highlightedRow, 1);
    expect(s.controller.selection.highlightedCol, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(s.controller.selection.highlightedRow, 2);
    expect(s.controller.selection.highlightedCol, 1);

    // Tab / Shift+Tab navigation.
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(s.controller.selection.highlightedCol, 2);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(s.controller.selection.highlightedCol, 1);

    // Extend selection and copy (Ctrl+C).
    await tester.tap(cellAt(1, 0));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();

    expect(s.copied, ['Rent\t1200']);
    expect(s.callbacks, isEmpty);

    // Escape clears selection.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(s.controller.selection.hasHighlight, isFalse);
  });

  testWidgets(
    'formula bar shows selected cell value read-only without accepting input',
    (tester) async {
      final s = await pumpReadOnlySheet(tester, showFormulaBar: true);

      await tester.tap(cellAt(1, 1));
      await tester.pump();

      expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('data_sheet_name_box')))
            .data,
        'B2',
      );
      final fieldFinder = find.byKey(
        const ValueKey('data_sheet_formula_field'),
      );
      final field = tester.widget<TextField>(fieldFinder);
      expect(field.readOnly, isTrue);
      expect(field.controller?.text, '1200');

      // Focusing or tapping the formula bar must not enter edit mode or
      // mutate the cell when unfocused.
      await tester.tap(fieldFinder);
      await tester.pump();
      expect(s.controller.selection.hasActiveCell, isFalse);

      await tester.enterText(fieldFinder, '9999');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      // Move to another cell — formula bar updates and B2 is untouched.
      await tester.tap(cellAt(2, 0));
      await tester.pump();
      expect(s.controller.cellAt(1, 1).value, '1200');
      expect(tester.widget<TextField>(fieldFinder).controller?.text, 'Food');
      expect(s.callbacks, isEmpty);
    },
  );
}
