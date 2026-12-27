import 'package:data_table/data_sheet.dart';
import 'package:data_table/src/data_sheet/cell/cell.dart';
import 'package:data_table/src/data_sheet/cell/editable_cell.dart';
import 'package:data_table/src/models/data_table.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
// Material ships its own DataTable/DataRow/DataCell — this package's models
// win here.
import 'package:material_ui/material_ui.dart' hide DataCell, DataRow, DataTable;

import '../support/sheet.dart';

/// A clipboard the test can read and seed, standing in for the system one.
class _FakeClipboard {
  String? text;

  DataSheetClipboard get clipboard => DataSheetClipboard(
    read: () async => text,
    write: (value) async => text = value,
  );
}

Future<(DataSheetController, _FakeClipboard)> _pumpClipboardSheet(
  WidgetTester tester,
  Size size,
) async {
  setSheetSize(tester, size);
  final controller = DataSheetController.fromTable(gridTable(6, 4));
  addTearDown(controller.dispose);
  final fake = _FakeClipboard();
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            DataSheetControlBar(
              controller: controller,
              clipboard: fake.clipboard,
            ),
            Expanded(
              child: DataSheet(
                controller: controller,
                table: DataTable([]),
                clipboard: fake.clipboard,
              ),
            ),
          ],
        ),
      ),
    ),
  );
  return (controller, fake);
}

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

Future<void> _selectB2toC3(WidgetTester tester) async {
  await tester.tap(cellAt(1, 1));
  await tester.pump();
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
  await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
}

Future<void> _tapBar(WidgetTester tester, String key) async {
  final button = find.byKey(ValueKey(key));
  await tester.ensureVisible(button);
  await tester.tap(button);
  await tester.pumpAndSettle();
}

Future<DataSheetController> _pumpGridSheet(WidgetTester tester, Size size) =>
    pumpSheet(tester, table: gridTable(30, 5), size: size);

String _nameBox(WidgetTester tester) => tester
    .widget<Text>(find.byKey(const ValueKey('data_sheet_name_box')))
    .data!;

Future<void> _shiftKey(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.pump();
}

Finder get _cellEditor => find.descendant(
  of: find.byType(EditableCell),
  matching: find.byType(TextField),
);

/// Pumps a sheet over `old` cells with (0, 0) highlighted, not editing.
Future<DataSheetController> _pumpHighlighted(WidgetTester tester) async {
  final controller = await pumpSheet(
    tester,
    table: tableOf([
      ['old', 'b'],
      ['c', 'd'],
    ]),
  );
  await tester.tap(cellAt(0, 0).first);
  await tester.pump();
  expect(controller.selection.highlightedRow, 0);
  expect(controller.selection.hasActiveCell, isFalse);
  return controller;
}

void main() {
  const size = wide;

  group('range clipboard', () {
    testWidgets('Ctrl+C copies the range as TSV, Ctrl+V pastes it', (
      tester,
    ) async {
      final (controller, fake) = await _pumpClipboardSheet(tester, size);
      await _selectB2toC3(tester);

      await _ctrl(tester, LogicalKeyboardKey.keyC);
      expect(fake.text, '1,1\t1,2\n2,1\t2,2');

      await tester.tap(cellAt(4, 0));
      await tester.pump();
      await _ctrl(tester, LogicalKeyboardKey.keyV);

      expect(controller.cellAt(4, 0).value, '1,1');
      expect(controller.cellAt(5, 1).value, '2,2');
      expect(controller.selection.range!.label, 'A5:B6');

      await _ctrl(tester, LogicalKeyboardKey.keyZ);
      expect(controller.cellAt(4, 0).value, '4,0');
      expect(controller.cellAt(5, 1).value, '5,1');
    });

    testWidgets('Ctrl+X copies then clears the range in one undo step', (
      tester,
    ) async {
      final (controller, fake) = await _pumpClipboardSheet(tester, size);
      await _selectB2toC3(tester);

      await _ctrl(tester, LogicalKeyboardKey.keyX);
      expect(fake.text, '1,1\t1,2\n2,1\t2,2');
      expect(controller.cellAt(1, 1).value, '');
      expect(controller.cellAt(2, 2).value, '');

      await _ctrl(tester, LogicalKeyboardKey.keyZ);
      expect(controller.cellAt(1, 1).value, '1,1');
      expect(controller.cellAt(2, 2).value, '2,2');
    });

    testWidgets('Delete clears the whole range', (tester) async {
      final (controller, _) = await _pumpClipboardSheet(tester, size);
      await _selectB2toC3(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await tester.pump();

      for (final (r, c) in [(1, 1), (1, 2), (2, 1), (2, 2)]) {
        expect(controller.cellAt(r, c).value, '', reason: 'r${r}c$c');
      }
      expect(controller.cellAt(0, 0).value, '0,0');
    });

    testWidgets('pasting from Google Sheets grows the sheet', (tester) async {
      final (controller, fake) = await _pumpClipboardSheet(tester, size);
      fake.text = 'a\t"multi\nline"\r\nb\tc\r\n';
      // Tap first so the sheet has keyboard focus.
      await tester.tap(cellAt(0, 0));
      controller.selection.goTo(5, 3);
      await tester.pump();

      await _ctrl(tester, LogicalKeyboardKey.keyV);

      expect(controller.rowCount, 7);
      expect(controller.colCount, 5);
      expect(controller.cellAt(5, 4).value, 'multi\nline');
      expect(controller.cellAt(6, 4).value, 'c');
    });

    testWidgets('Ctrl+D fills the top row down the range', (tester) async {
      final (controller, _) = await _pumpClipboardSheet(tester, size);
      await _selectB2toC3(tester);

      await _ctrl(tester, LogicalKeyboardKey.keyD);

      expect(controller.cellAt(2, 1).value, '1,1');
      expect(controller.cellAt(2, 2).value, '1,2');
      expect(controller.cellAt(3, 1).value, '3,1', reason: 'outside range');
    });

    testWidgets('control bar copy, cut, paste and clear act on the range', (
      tester,
    ) async {
      final (controller, fake) = await _pumpClipboardSheet(tester, size);
      await _selectB2toC3(tester);

      for (final key in [
        'data_sheet_copy',
        'data_sheet_cut',
        'data_sheet_paste',
        'data_sheet_clear_range',
      ]) {
        expect(find.byKey(ValueKey(key)), findsOneWidget, reason: key);
      }
      expect(find.byTooltip('Copy'), findsOneWidget);
      expect(find.byTooltip('Cut'), findsOneWidget);
      expect(find.byTooltip('Paste'), findsOneWidget);
      expect(find.byTooltip('Clear selected cells'), findsOneWidget);

      await _tapBar(tester, 'data_sheet_copy');
      expect(fake.text, '1,1\t1,2\n2,1\t2,2');

      await _tapBar(tester, 'data_sheet_clear_range');
      expect(controller.cellAt(1, 1).value, '');

      await _tapBar(tester, 'data_sheet_paste');
      expect(controller.cellAt(1, 1).value, '1,1');
      expect(controller.cellAt(2, 2).value, '2,2');

      await _tapBar(tester, 'data_sheet_cut');
      expect(controller.cellAt(1, 1).value, '');
      expect(fake.text, '1,1\t1,2\n2,1\t2,2');
    });
  });

  testWidgets('without an app clipboard, copy and paste stay in memory', (
    tester,
  ) async {
    final controller = await pumpSheet(
      tester,
      table: tableOf([
        ['a', ''],
      ]),
    );
    await tester.tap(cellAt(0, 0));
    await tester.pump();
    await _ctrl(tester, LogicalKeyboardKey.keyC);
    await tester.tap(cellAt(0, 1));
    await tester.pump();
    await _ctrl(tester, LogicalKeyboardKey.keyV);
    expect(controller.cellAt(0, 1).value, 'a');
  });

  group('DataSheetControlScheme selection bindings', () {
    test('defaults bind Shift+arrows and Ctrl+A', () {
      final scheme = DataSheetControlScheme.defaults();
      expect(scheme.extendDown, [
        const KeyboardShortcut(LogicalKeyboardKey.arrowDown, shift: true),
      ]);
      expect(scheme.extendLeft.single.shift, true);
      expect(scheme.selectAll, [
        KeyboardShortcut.ctrl(LogicalKeyboardKey.keyA),
      ]);
    });

    test('round-trips through JSON', () {
      final scheme = DataSheetControlScheme.defaults().copyWith(
        extendUp: [KeyboardShortcut.ctrlShift(LogicalKeyboardKey.keyK)],
        selectAll: [],
      );
      final restored = DataSheetControlScheme.fromJson(scheme.toJson());
      expect(restored.extendUp, scheme.extendUp);
      expect(restored.selectAll, isEmpty);
    });

    test('a scheme saved before selection existed gets the defaults', () {
      final json = DataSheetControlScheme.defaults().toJson()
        ..remove('extendRight')
        ..remove('selectAll');
      final restored = DataSheetControlScheme.fromJson(json);
      expect(
        restored.extendRight,
        DataSheetControlScheme.defaults().extendRight,
      );
      expect(restored.selectAll, DataSheetControlScheme.defaults().selectAll);
    });
  });

  group('range selection', () {
    testWidgets('a single tap still highlights one cell', (tester) async {
      final controller = await _pumpGridSheet(tester, size);
      await tester.tap(cellAt(1, 1));
      await tester.pump();

      expect(controller.selection.highlightedRow, 1);
      expect(controller.selection.hasRange, false);
      expect(_nameBox(tester), 'B2');
    });

    testWidgets('Shift+arrows extend the range and arrows collapse it', (
      tester,
    ) async {
      final controller = await _pumpGridSheet(tester, size);
      await tester.tap(cellAt(1, 1));
      await tester.pump();

      await _shiftKey(tester, LogicalKeyboardKey.arrowDown);
      await _shiftKey(tester, LogicalKeyboardKey.arrowDown);
      await _shiftKey(tester, LogicalKeyboardKey.arrowRight);

      expect(_nameBox(tester), 'B2:C4');
      expect(controller.selection.highlightedRow, 1);
      expect(controller.selection.highlightedCol, 1);

      await _shiftKey(tester, LogicalKeyboardKey.arrowUp);
      expect(_nameBox(tester), 'B2:C3');

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(controller.selection.hasRange, false);
      expect(_nameBox(tester), 'B3');
    });

    testWidgets('Shift+arrow stops at the sheet edge', (tester) async {
      await _pumpGridSheet(tester, size);
      await tester.tap(cellAt(0, 0));
      await tester.pump();

      await _shiftKey(tester, LogicalKeyboardKey.arrowUp);
      await _shiftKey(tester, LogicalKeyboardKey.arrowLeft);
      expect(_nameBox(tester), 'A1');
    });

    testWidgets('Shift+click extends from the highlighted cell', (
      tester,
    ) async {
      final controller = await _pumpGridSheet(tester, size);
      await tester.tap(cellAt(3, 2));
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(cellAt(1, 0));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();

      expect(_nameBox(tester), 'A2:C4');
      expect(controller.selection.hasActiveCell, false);
    });

    testWidgets('range cells are tinted and the anchor is not', (tester) async {
      await _pumpGridSheet(tester, size);
      await tester.tap(cellAt(1, 1));
      await tester.pump();
      await _shiftKey(tester, LogicalKeyboardKey.arrowDown);
      await _shiftKey(tester, LogicalKeyboardKey.arrowRight);

      Cell cellWidget(int r, int c) => tester.widget<Cell>(cellAt(r, c));
      expect(cellWidget(2, 2).isInRange, true);
      expect(cellWidget(3, 3).isInRange, false);

      final primary = Theme.of(
        tester.element(cellAt(1, 1)),
      ).colorScheme.primary.withValues(alpha: kRangeTintAlpha);
      BoxDecoration decorationAt(int r, int c) =>
          tester
                  .widget<Container>(
                    find.descendant(
                      of: cellAt(r, c),
                      matching: find.byType(Container),
                    ),
                  )
                  .decoration!
              as BoxDecoration;
      expect(decorationAt(2, 2).color, primary);
      expect(decorationAt(1, 1).color, isNull);
      expect(decorationAt(3, 3).color, isNull);
    });

    testWidgets('a mouse drag selects the cells it crosses', (tester) async {
      final controller = await _pumpGridSheet(tester, size);
      final gesture = await tester.startGesture(
        tester.getCenter(cellAt(1, 0)),
        kind: PointerDeviceKind.mouse,
      );
      await gesture.moveTo(tester.getCenter(cellAt(2, 1)));
      await gesture.moveTo(tester.getCenter(cellAt(4, 2)));
      await gesture.up();
      await tester.pump();

      expect(_nameBox(tester), 'A2:C5');
      expect(controller.selection.highlightedRow, 1);
      expect(controller.selection.highlightedCol, 0);
    });

    testWidgets('a long-press drag on touch selects a range', (tester) async {
      await _pumpGridSheet(tester, size);
      final gesture = await tester.startGesture(tester.getCenter(cellAt(1, 0)));
      await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
      await gesture.moveTo(tester.getCenter(cellAt(2, 1)));
      await gesture.moveTo(tester.getCenter(cellAt(3, 2)));
      await gesture.up();
      await tester.pump();

      expect(_nameBox(tester), 'A2:C4');
    });

    testWidgets('a touch swipe scrolls instead of selecting', (tester) async {
      final controller = await _pumpGridSheet(tester, size);
      final before = tester.getTopLeft(cellAt(5, 0)).dy;

      await tester.dragFrom(
        tester.getCenter(cellAt(8, 0)),
        const Offset(0, -200),
      );
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(cellAt(5, 0)).dy, lessThan(before));
      expect(controller.selection.hasRange, false);
    });

    testWidgets('a column header click selects the whole column', (
      tester,
    ) async {
      final controller = await _pumpGridSheet(tester, size);
      await tester.tap(find.byKey(const ValueKey('col_header_1')));
      await tester.pump();

      expect(_nameBox(tester), 'B1:B30');
      expect(controller.selection.highlightedRow, 0);
      expect(controller.selection.highlightedCol, 1);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(find.byKey(const ValueKey('col_header_2')));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(_nameBox(tester), 'B1:C30');
    });

    testWidgets('a row header click selects the whole row', (tester) async {
      await _pumpGridSheet(tester, size);
      await tester.tap(find.byKey(const ValueKey('row_num_2')));
      await tester.pump();
      expect(_nameBox(tester), 'A3:E3');

      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.tap(find.byKey(const ValueKey('row_num_4')));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(_nameBox(tester), 'A3:E5');
    });

    testWidgets('a header click commits a pending edit', (tester) async {
      final controller = await _pumpGridSheet(tester, size);
      await tester.tap(cellAt(0, 0));
      await tester.pump();
      await tester.tap(cellAt(0, 0));
      await tester.pump();
      expect(controller.selection.hasActiveCell, true);
      await tester.enterText(find.byType(TextField).last, 'edited');

      await tester.tap(find.byKey(const ValueKey('row_num_3')));
      await tester.pump();

      expect(controller.cellAt(0, 0).value, 'edited');
      expect(_nameBox(tester), 'A4:E4');
    });

    testWidgets('Ctrl+A selects every cell', (tester) async {
      await _pumpGridSheet(tester, size);
      await tester.tap(cellAt(2, 2));
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(_nameBox(tester), 'A1:E30');
    });
  });

  group('selection model', () {
    group('DataSheetSelectionModel', () {
      late DataSheetSelectionModel selection;

      setUp(() {
        selection = DataSheetSelectionModel();
      });

      tearDown(() {
        selection.dispose();
      });

      test('initial state has no active cell or highlight', () {
        expect(selection.hasActiveCell, false);
        expect(selection.hasHighlight, false);
        expect(selection.activeRow, -1);
        expect(selection.activeCol, -1);
        expect(selection.highlightedRow, -1);
        expect(selection.highlightedCol, -1);
      });

      group('setActive', () {
        test('marks cell as active', () {
          selection.setActive(2, 3);
          expect(selection.activeRow, 2);
          expect(selection.activeCol, 3);
          expect(selection.hasActiveCell, true);
        });

        test('clears any existing highlight', () {
          selection.setHighlighted(1, 1);
          selection.setActive(2, 3);
          expect(selection.hasHighlight, false);
          expect(selection.highlightedRow, -1);
        });
      });

      group('setHighlighted', () {
        test('marks cell as highlighted', () {
          selection.setHighlighted(1, 2);
          expect(selection.highlightedRow, 1);
          expect(selection.highlightedCol, 2);
          expect(selection.hasHighlight, true);
        });

        test('does not clear an active cell', () {
          selection.setActive(0, 0);
          selection.setHighlighted(1, 1);
          expect(selection.hasActiveCell, true);
          expect(selection.activeRow, 0);
        });
      });

      group('goTo', () {
        test('sets highlight and clears active cell', () {
          selection.setActive(1, 1);
          selection.goTo(3, 4);
          expect(selection.highlightedRow, 3);
          expect(selection.highlightedCol, 4);
          expect(selection.hasActiveCell, false);
          expect(selection.activeRow, -1);
        });
      });

      group('clear', () {
        test('clears both active cell and highlight', () {
          selection.setActive(1, 1);
          selection.setHighlighted(2, 2);
          selection.clear();
          expect(selection.hasActiveCell, false);
          expect(selection.hasHighlight, false);
        });
      });

      group('contextRow / contextCol', () {
        test('returns highlighted row/col when highlighted', () {
          selection.setActive(0, 0);
          selection.setHighlighted(2, 3);
          expect(selection.contextRow, 2);
          expect(selection.contextCol, 3);
        });

        test('falls back to active row/col when no highlight', () {
          selection.setActive(1, 2);
          expect(selection.contextRow, 1);
          expect(selection.contextCol, 2);
        });
      });
    });

    group('range selection model', () {
      late DataSheetSelectionModel selection;

      setUp(() => selection = DataSheetSelectionModel());
      tearDown(() => selection.dispose());

      test('no highlight means no range', () {
        expect(selection.range, isNull);
        expect(selection.hasRange, false);
      });

      test('a highlighted cell is a one-cell range', () {
        selection.setHighlighted(1, 1);
        expect(selection.range, CellRange.fromCorners(1, 1, 1, 1));
        expect(selection.hasRange, false);
        expect(selection.extentRow, 1);
        expect(selection.extentCol, 1);
      });

      test('extendTo keeps the active cell and moves the far corner', () {
        selection.setHighlighted(1, 1);
        selection.extendTo(8, 3);
        expect(selection.highlightedRow, 1);
        expect(selection.highlightedCol, 1);
        expect(selection.extentRow, 8);
        expect(selection.extentCol, 3);
        expect(selection.hasRange, true);
        expect(selection.range!.label, 'B2:D9');
      });

      test('extendTo up and left normalizes the range', () {
        selection.setHighlighted(4, 4);
        selection.extendTo(2, 1);
        expect(
          selection.range,
          const CellRange(top: 2, left: 1, bottom: 4, right: 4),
        );
      });

      test('extendTo with no highlight starts at the target', () {
        selection.extendTo(2, 2);
        expect(selection.highlightedRow, 2);
        expect(selection.highlightedCol, 2);
        expect(selection.hasRange, false);
      });

      test('extendTo commits nothing while a cell is being edited', () {
        selection.setActive(1, 1);
        selection.extendTo(3, 3);
        expect(selection.hasActiveCell, false);
        expect(selection.highlightedRow, 1);
        expect(selection.range!.label, 'B2:D4');
      });

      test('setHighlighted collapses the range', () {
        selection.setHighlighted(1, 1);
        selection.extendTo(3, 3);
        selection.setHighlighted(0, 0);
        expect(selection.hasRange, false);
        expect(selection.range!.label, 'A1');
      });

      test('goTo, setActive and clear collapse the range', () {
        selection.setHighlighted(1, 1);
        selection.extendTo(3, 3);
        selection.goTo(5, 5);
        expect(selection.hasRange, false);

        selection.extendTo(6, 6);
        selection.setActive(0, 0);
        expect(selection.hasRange, false);
        expect(selection.range, isNull);

        selection.setHighlighted(1, 1);
        selection.extendTo(2, 2);
        selection.clear();
        expect(selection.range, isNull);
        expect(selection.extentRow, -1);
      });

      test('selectRange sets the anchor and far corner', () {
        selection.setActive(0, 0);
        selection.selectRange(2, 0, 2, 4);
        expect(selection.hasActiveCell, false);
        expect(selection.highlightedRow, 2);
        expect(selection.highlightedCol, 0);
        expect(selection.range!.label, 'A3:E3');
      });

      test('isInRange covers every cell of the rectangle', () {
        selection.setHighlighted(1, 1);
        selection.extendTo(2, 3);
        expect(selection.isInRange(1, 1), true);
        expect(selection.isInRange(2, 3), true);
        expect(selection.isInRange(0, 1), false);
        expect(selection.isInRange(1, 4), false);
      });
    });

    group('notifies listeners', () {
      for (final (name, before, act)
          in <
            (
              String,
              void Function(DataSheetSelectionModel),
              void Function(DataSheetSelectionModel),
            )
          >[
            ('setActive', (_) {}, (s) => s.setActive(0, 0)),
            ('setHighlighted', (_) {}, (s) => s.setHighlighted(0, 0)),
            ('goTo', (_) {}, (s) => s.goTo(2, 2)),
            ('clear', (_) {}, (s) => s.clear()),
            (
              'extendTo',
              (s) => s.setHighlighted(0, 0),
              (s) => s.extendTo(1, 1),
            ),
          ]) {
        test(name, () {
          final selection = DataSheetSelectionModel();
          addTearDown(selection.dispose);
          before(selection);
          var notified = false;
          selection.addListener(() => notified = true);
          act(selection);
          expect(notified, true);
        });
      }
    });

    group('CellRange', () {
      test('label of a single cell has no colon', () {
        expect(CellRange.fromCorners(0, 0, 0, 0).label, 'A1');
      });

      test('label spans multi-letter columns', () {
        expect(CellRange.fromCorners(0, 26, 99, 27).label, 'AA1:AB100');
      });

      test('row and column counts', () {
        final r = CellRange.fromCorners(1, 1, 8, 3);
        expect(r.rowCount, 8);
        expect(r.colCount, 3);
        expect(r.isSingleCell, false);
        expect(r.containsRow(8), true);
        expect(r.containsCol(4), false);
      });
    });
  });

  group('type to edit', () {
    testWidgets('typing on a highlighted cell keeps the first character', (
      tester,
    ) async {
      final controller = await _pumpHighlighted(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
      await tester.pumpAndSettle();

      final editor = tester.widget<TextField>(_cellEditor).controller!;
      expect(editor.text, 'h');
      expect(editor.selection, const TextSelection.collapsed(offset: 1));

      // The platform appends the next character to the focused editor.
      tester.testTextInput.updateEditingValue(
        const TextEditingValue(
          text: 'hi',
          selection: TextSelection.collapsed(offset: 2),
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(controller.cellAt(0, 0).value, 'hi');
    });

    testWidgets('Escape after typing restores the old value', (tester) async {
      final controller = await _pumpHighlighted(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(controller.cellAt(0, 0).value, 'old');
    });

    testWidgets('arrows on a highlighted cell move without editing', (
      tester,
    ) async {
      final controller = await _pumpHighlighted(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();

      expect(controller.selection.highlightedRow, 1);
      expect(controller.selection.hasActiveCell, isFalse);
      expect(controller.cellAt(0, 0).value, 'old');
    });

    testWidgets('a Ctrl combination does not type into the cell', (
      tester,
    ) async {
      final controller = await _pumpHighlighted(tester);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.text('q'), findsNothing);
      expect(controller.cellAt(0, 0).value, 'old');
    });
  });
}
