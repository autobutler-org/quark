import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart';
import 'package:data_table/src/data_sheet/cell/heading/heading_cells.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide DataCell, DataRow, DataTable;

import '../support/sheet.dart';

List<List<String>> _values(DataSheetController c) => [
  for (var r = 0; r < c.rowCount; r++)
    [for (var col = 0; col < c.colCount; col++) c.cellAt(r, col).value],
];

DataSheetController _make(List<List<String>> values) {
  final c = sheetOf(values);
  addTearDown(c.dispose);
  return c;
}

/// A 3x3 sheet of `a`..`i`, row by row.
DataSheetController _grid() => sheetOf([
  ['a', 'b', 'c'],
  ['d', 'e', 'f'],
  ['g', 'h', 'i'],
]);

CellRange _range(int top, int left, int bottom, int right) =>
    CellRange(top: top, left: left, bottom: bottom, right: right);

void main() {
  group('DataSheetController', () {
    group('updateCell', () {
      test('updates cell value', () {
        final c = sheetOf([
          ['old', 'b'],
        ]);
        c.updateCell(0, 0, DataCell('new'));
        expect(c.cellAt(0, 0).value, 'new');
        c.dispose();
      });

      test('notifies listeners', () {
        final c = sheetOf([
          ['a'],
        ]);
        var notified = false;
        c.addListener(() => notified = true);
        c.updateCell(0, 0, DataCell('b'));
        expect(notified, true);
        c.dispose();
      });
    });

    group('clearCell', () {
      test('clears a single cell value', () {
        final c = sheetOf([
          ['hello', 'world'],
        ]);
        c.clearCell(0, 0);
        expect(c.cellAt(0, 0).value, '');
        expect(c.cellAt(0, 1).value, 'world');
        c.dispose();
      });

      test('does nothing for out-of-bounds indices', () {
        final c = sheetOf([
          ['a'],
        ]);
        expect(() => c.clearCell(5, 5), returnsNormally);
        c.dispose();
      });
    });

    group('clearRow', () {
      test('clears all cells in the row', () {
        final c = sheetOf([
          ['a', 'b', 'c'],
          ['d', 'e', 'f'],
        ]);
        c.clearRow(0);
        expect(c.cellAt(0, 0).value, '');
        expect(c.cellAt(0, 1).value, '');
        expect(c.cellAt(0, 2).value, '');
        expect(c.cellAt(1, 0).value, 'd');
        c.dispose();
      });
    });

    group('clearColumn', () {
      test('clears all cells in the column', () {
        final c = sheetOf([
          ['a', 'b'],
          ['c', 'd'],
        ]);
        c.clearColumn(1);
        expect(c.cellAt(0, 1).value, '');
        expect(c.cellAt(1, 1).value, '');
        expect(c.cellAt(0, 0).value, 'a');
        c.dispose();
      });
    });

    group('addRow', () {
      test('appends an empty row', () {
        final c = sheetOf([
          ['a', 'b'],
        ]);
        c.addRow();
        expect(c.rowCount, 2);
        expect(c.cellAt(1, 0).value, '');
        expect(c.cellAt(1, 1).value, '');
        c.dispose();
      });
    });

    group('insertRowAt', () {
      test('inserts at the given index', () {
        final c = sheetOf([
          ['a'],
          ['c'],
        ]);
        c.insertRowAt(1, cells: [DataCell('b')]);
        expect(c.rowCount, 3);
        expect(c.cellAt(1, 0).value, 'b');
        expect(c.cellAt(2, 0).value, 'c');
        c.dispose();
      });

      test('clamps to end when index exceeds rowCount', () {
        final c = sheetOf([
          ['a'],
        ]);
        c.insertRowAt(99);
        expect(c.rowCount, 2);
        c.dispose();
      });
    });

    group('deleteRowAt', () {
      test('removes the row at index', () {
        final c = sheetOf([
          ['a'],
          ['b'],
          ['c'],
        ]);
        c.deleteRowAt(1);
        expect(c.rowCount, 2);
        expect(c.cellAt(0, 0).value, 'a');
        expect(c.cellAt(1, 0).value, 'c');
        c.dispose();
      });

      test('does nothing for out-of-bounds index', () {
        final c = sheetOf([
          ['a'],
        ]);
        expect(() => c.deleteRowAt(5), returnsNormally);
        expect(c.rowCount, 1);
        c.dispose();
      });
    });

    group('duplicateRow', () {
      test('inserts copy immediately after source', () {
        final c = sheetOf([
          ['x', 'y'],
          ['z', 'w'],
        ]);
        c.duplicateRow(0);
        expect(c.rowCount, 3);
        expect(c.cellAt(1, 0).value, 'x');
        expect(c.cellAt(1, 1).value, 'y');
        expect(c.cellAt(2, 0).value, 'z');
        c.dispose();
      });
    });

    group('addColumn', () {
      test('appends an empty column to all rows', () {
        final c = sheetOf([
          ['a', 'b'],
          ['c', 'd'],
        ]);
        c.addColumn();
        expect(c.colCount, 3);
        expect(c.cellAt(0, 2).value, '');
        expect(c.cellAt(1, 2).value, '');
        c.dispose();
      });

      test('grows columnWidths on addColumn', () {
        final c = sheetOf([
          ['a'],
        ]);
        c.addColumn();
        expect(c.columnWidths.length, 2);
        c.dispose();
      });
    });

    group('deleteColumnAt', () {
      test('removes the column at index', () {
        final c = sheetOf([
          ['a', 'b', 'c'],
        ]);
        c.deleteColumnAt(1);
        expect(c.colCount, 2);
        expect(c.cellAt(0, 0).value, 'a');
        expect(c.cellAt(0, 1).value, 'c');
        c.dispose();
      });
    });

    group('duplicateColumn', () {
      test('inserts copy immediately after source', () {
        final c = sheetOf([
          ['x', 'y'],
        ]);
        c.duplicateColumn(0);
        expect(c.colCount, 3);
        expect(c.cellAt(0, 1).value, 'x');
        expect(c.cellAt(0, 2).value, 'y');
        c.dispose();
      });
    });

    group('rowHeights', () {
      test('addRow appends a new rowHeight', () {
        final c = sheetOf([
          ['a'],
        ]);
        c.addRow();
        expect(c.rowHeights.length, 2);
        c.dispose();
      });

      test('insertRowAt inserts a rowHeight at the correct index', () {
        final c = sheetOf([
          ['a'],
          ['b'],
        ]);
        c.setRowHeight(1, 60.0);
        c.insertRowAt(1);
        expect(c.rowHeights[1], 40.0); // new default
        expect(c.rowHeights[2], 60.0); // previous row 1 shifted down
        c.dispose();
      });

      test('deleteRowAt removes the corresponding rowHeight', () {
        final c = sheetOf([
          ['a'],
          ['b'],
          ['c'],
        ]);
        c.setRowHeight(1, 80.0);
        c.deleteRowAt(0);
        expect(c.rowHeights.length, 2);
        expect(c.rowHeights[0], 80.0);
        c.dispose();
      });

      test('duplicateRow copies the source rowHeight', () {
        final c = sheetOf([
          ['a'],
          ['b'],
        ]);
        c.setRowHeight(0, 55.0);
        c.duplicateRow(0);
        expect(c.rowHeights[1], 55.0);
        c.dispose();
      });
    });

    group('setColumnWidth', () {
      test('updates the width at the given index', () {
        final c = sheetOf([
          ['a', 'b'],
        ]);
        c.setColumnWidth(0, 150.0);
        expect(c.columnWidths[0], 150.0);
        c.dispose();
      });

      test('clamps to kMinColumnWidth', () {
        final c = sheetOf([
          ['a'],
        ]);
        c.setColumnWidth(0, 0.0);
        expect(c.columnWidths[0], kMinColumnWidth);
        c.dispose();
      });

      test('does nothing for out-of-range index', () {
        final c = sheetOf([
          ['a'],
        ]);
        expect(() => c.setColumnWidth(5, 100.0), returnsNormally);
        c.dispose();
      });
    });

    group('setRowHeight', () {
      test('updates the height at the given index', () {
        final c = sheetOf([
          ['a'],
          ['b'],
        ]);
        c.setRowHeight(1, 60.0);
        expect(c.rowHeights[1], 60.0);
        c.dispose();
      });

      test('clamps to kMinRowHeight', () {
        final c = sheetOf([
          ['a'],
        ]);
        c.setRowHeight(0, 0.0);
        expect(c.rowHeights[0], kMinRowHeight);
        c.dispose();
      });
    });

    group('autoSizeColumn', () {
      test('does nothing for out-of-range column', () {
        final c = sheetOf([
          ['a'],
        ]);
        expect(() => c.autoSizeColumn(5), returnsNormally);
        c.dispose();
      });
    });

    group('autoSizeRow', () {
      test('does nothing for out-of-range row', () {
        final c = sheetOf([
          ['a'],
        ]);
        expect(() => c.autoSizeRow(5), returnsNormally);
        c.dispose();
      });
    });

    group('sortByColumn', () {
      test('sorts lexicographically ascending', () {
        final c = sheetOf([
          ['banana'],
          ['apple'],
          ['cherry'],
        ]);
        c.sortByColumn(0);
        expect(c.cellAt(0, 0).value, 'apple');
        expect(c.cellAt(1, 0).value, 'banana');
        expect(c.cellAt(2, 0).value, 'cherry');
        c.dispose();
      });

      test('sorts descending', () {
        final c = sheetOf([
          ['1'],
          ['3'],
          ['2'],
        ]);
        c.sortByColumn(0, ascending: false);
        expect(c.cellAt(0, 0).value, '3');
        expect(c.cellAt(1, 0).value, '2');
        expect(c.cellAt(2, 0).value, '1');
        c.dispose();
      });

      test('sorts numerically when values are numbers', () {
        final c = sheetOf([
          ['10'],
          ['9'],
          ['100'],
        ]);
        c.sortByColumn(0);
        expect(c.cellAt(0, 0).value, '9');
        expect(c.cellAt(1, 0).value, '10');
        expect(c.cellAt(2, 0).value, '100');
        c.dispose();
      });
    });

    group('removeDuplicateRows', () {
      test('removes exact duplicates, keeping first occurrence', () {
        final c = sheetOf([
          ['a', 'b'],
          ['c', 'd'],
          ['a', 'b'],
        ]);
        c.removeDuplicateRows();
        expect(c.rowCount, 2);
        expect(c.cellAt(0, 0).value, 'a');
        expect(c.cellAt(1, 0).value, 'c');
        c.dispose();
      });

      test('does nothing when there are no duplicates', () {
        final c = sheetOf([
          ['a'],
          ['b'],
        ]);
        c.removeDuplicateRows();
        expect(c.rowCount, 2);
        c.dispose();
      });
    });

    group('fillDown', () {
      test('fills source value to all rows below', () {
        final c = sheetOf([
          ['src', 'x'],
          ['', 'y'],
          ['', 'z'],
        ]);
        c.fillDown(0, 0);
        expect(c.cellAt(1, 0).value, 'src');
        expect(c.cellAt(2, 0).value, 'src');
        expect(c.cellAt(0, 1).value, 'x');
        c.dispose();
      });
    });

    group('fillRight', () {
      test('fills source value to all columns to the right', () {
        final c = sheetOf([
          ['src', '', ''],
        ]);
        c.fillRight(0, 0);
        expect(c.cellAt(0, 1).value, 'src');
        expect(c.cellAt(0, 2).value, 'src');
        c.dispose();
      });
    });

    group('findCells', () {
      test('returns matching cell positions', () {
        final c = sheetOf([
          ['hello', 'world'],
          ['foo', 'hello'],
        ]);
        final results = c.findCells('hello');
        expect(results.length, 2);
        expect(results[0], (row: 0, col: 0));
        expect(results[1], (row: 1, col: 1));
        c.dispose();
      });

      test('is case-insensitive by default', () {
        final c = sheetOf([
          ['Hello'],
        ]);
        expect(c.findCells('hello').length, 1);
        c.dispose();
      });

      test('is case-sensitive when requested', () {
        final c = sheetOf([
          ['Hello'],
        ]);
        expect(c.findCells('hello', caseSensitive: true).length, 0);
        c.dispose();
      });

      test('returns empty list when no match', () {
        final c = sheetOf([
          ['abc'],
        ]);
        expect(c.findCells('xyz'), isEmpty);
        c.dispose();
      });
    });

    group('replaceCells', () {
      test('replaces all occurrences and returns count', () {
        final c = sheetOf([
          ['foo', 'foobar'],
          ['baz', 'foo'],
        ]);
        final count = c.replaceCells('foo', 'qux');
        expect(count, 3);
        expect(c.cellAt(0, 0).value, 'qux');
        expect(c.cellAt(0, 1).value, 'quxbar');
        expect(c.cellAt(1, 1).value, 'qux');
        c.dispose();
      });

      test('returns 0 and does not modify when from is empty', () {
        final c = sheetOf([
          ['abc'],
        ]);
        final count = c.replaceCells('', 'x');
        expect(count, 0);
        expect(c.cellAt(0, 0).value, 'abc');
        c.dispose();
      });
    });

    group('undo / redo', () {
      test('canUndo is false initially', () {
        final c = sheetOf([
          ['a'],
        ]);
        expect(c.canUndo, false);
        c.dispose();
      });

      test('canUndo becomes true after a mutating operation', () {
        final c = sheetOf([
          ['a'],
        ]);
        c.clearCell(0, 0);
        expect(c.canUndo, true);
        c.dispose();
      });

      test('undo reverses last change', () {
        final c = sheetOf([
          ['original'],
        ]);
        c.clearCell(0, 0);
        c.undo();
        expect(c.cellAt(0, 0).value, 'original');
        c.dispose();
      });

      test('redo reapplies undone change', () {
        final c = sheetOf([
          ['original'],
        ]);
        c.clearCell(0, 0);
        c.undo();
        c.redo();
        expect(c.cellAt(0, 0).value, '');
        c.dispose();
      });

      test('redo stack is cleared after a new mutation', () {
        final c = sheetOf([
          ['a'],
        ]);
        c.clearCell(0, 0);
        c.undo();
        c.clearCell(0, 0);
        expect(c.canRedo, false);
        c.dispose();
      });
    });

    group('range operations', () {
      const topLeft = CellRange(top: 0, left: 0, bottom: 1, right: 1);

      test('valuesIn reads the range row by row', () {
        final c = _grid();
        expect(c.valuesIn(topLeft), [
          ['a', 'b'],
          ['d', 'e'],
        ]);
        c.dispose();
      });

      test('deleteRowAt with a count removes the rows in one undo step', () {
        final c = _grid();
        c.selection.selectRange(2, 0, 1, 0);
        c.deleteRowAt(1, count: 2);
        expect(_values(c), [
          ['a', 'b', 'c'],
        ]);
        // The selection is collapsed onto a cell that still exists.
        expect(
          c.selection.range,
          const CellRange(top: 0, left: 0, bottom: 0, right: 0),
        );
        c.undo();
        expect(c.rowCount, 3);
        c.dispose();
      });

      test('deleteColumnAt with a count removes the columns', () {
        final c = _grid();
        c.deleteColumnAt(0, count: 2);
        expect(_values(c), [
          ['c'],
          ['f'],
          ['i'],
        ]);
        expect(c.columnWidths.length, 1);
        c.dispose();
      });

      test('clearRow and clearColumn take a count', () {
        final c = _grid();
        c.clearRow(0, count: 2);
        c.clearColumn(2);
        expect(_values(c), [
          ['', '', ''],
          ['', '', ''],
          ['g', 'h', ''],
        ]);
        c.dispose();
      });
    });
  });

  group('TSV', () {
    test('rangeToTsv joins cells with tabs and rows with newlines', () {
      final c = _make([
        ['a', 'b', 'c'],
        ['d', 'e', 'f'],
      ]);
      expect(c.rangeToTsv(_range(0, 1, 1, 2)), 'b\tc\ne\tf');
    });

    test('rangeToTsv defaults to the selected range', () {
      final c = _make([
        ['a', 'b'],
        ['c', 'd'],
      ]);
      c.selection.selectRange(1, 0, 1, 1);
      expect(c.rangeToTsv(), 'c\td');
    });

    test('rangeToTsv quotes tabs, newlines and quotes the way Sheets does', () {
      final c = _make([
        ['tab\there', 'line\nbreak', 'say "hi"', 'plain'],
      ]);
      expect(
        c.rangeToTsv(_range(0, 0, 0, 3)),
        '"tab\there"\t"line\nbreak"\t"say ""hi"""\tplain',
      );
    });

    test('formulas copy as their text, not their value', () {
      final c = _make([
        ['1', '=A1+1'],
      ]);
      expect(c.displayValueAt(0, 1), '2');
      expect(c.rangeToTsv(_range(0, 0, 0, 1)), '1\t=A1+1');
    });

    test('parseTsv reads quoted fields, CRLF and a trailing newline', () {
      expect(
        DataSheetController.parseTsv(
          '"tab\there"\t"line\r\nbreak"\t"say ""hi"""\r\nx\t\ty\r\n',
        ),
        [
          ['tab\there', 'line\r\nbreak', 'say "hi"'],
          ['x', '', 'y'],
        ],
      );
    });

    test('parseTsv keeps a quote inside an unquoted field literally', () {
      expect(DataSheetController.parseTsv('5" pipe\tok'), [
        ['5" pipe', 'ok'],
      ]);
    });

    test('parseTsv pads ragged rows to the widest', () {
      expect(DataSheetController.parseTsv('a\tb\tc\nd'), [
        ['a', 'b', 'c'],
        ['d', '', ''],
      ]);
    });

    test('copy then paste round-trips awkward values', () {
      final values = [
        ['tab\there', 'line\nbreak'],
        ['say "hi"', '"quoted"'],
        ['', '=SUM(A1:B1)'],
      ];
      final src = _make(values);
      final tsv = src.rangeToTsv(_range(0, 0, 2, 1));
      expect(DataSheetController.parseTsv(tsv), values);

      final dst = _make([
        ['', ''],
        ['', ''],
        ['', ''],
      ]);
      dst.pasteTsv(tsv, _range(0, 0, 0, 0));
      expect(_values(dst), values);
    });
  });

  group('pasteTsv', () {
    test('a block larger than the selection expands from its top-left', () {
      final c = _make([
        ['', '', ''],
        ['', '', ''],
        ['', '', ''],
      ]);
      c.pasteTsv('1\t2\n3\t4', _range(1, 1, 1, 1));
      expect(_values(c), [
        ['', '', ''],
        ['', '1', '2'],
        ['', '3', '4'],
      ]);
      expect(c.selection.range, _range(1, 1, 2, 2));
    });

    test('grows the sheet when the block runs past its edge', () {
      final c = _make([
        ['x', 'y'],
        ['z', 'w'],
      ]);
      c.pasteTsv('1\t2\t3\n4\t5\t6', _range(1, 1, 1, 1));
      expect(c.rowCount, 3);
      expect(c.colCount, 4);
      expect(c.columnWidths.length, 4);
      expect(c.rowHeights.length, 3);
      expect(_values(c), [
        ['x', 'y', '', ''],
        ['z', '1', '2', '3'],
        ['', '4', '5', '6'],
      ]);
    });

    test('a single value fills the whole selected range', () {
      final c = _make([
        ['a', 'b', 'c'],
        ['d', 'e', 'f'],
      ]);
      c.pasteTsv('z', _range(0, 0, 1, 1));
      expect(_values(c), [
        ['z', 'z', 'c'],
        ['z', 'z', 'f'],
      ]);
      expect(c.selection.range, _range(0, 0, 1, 1));
    });

    test('a block tiles a range that is a multiple of its size', () {
      final c = _make([
        ['', '', '', ''],
        ['', '', '', ''],
      ]);
      c.pasteTsv('1\t2', _range(0, 0, 1, 3));
      expect(_values(c), [
        ['1', '2', '1', '2'],
        ['1', '2', '1', '2'],
      ]);
    });

    test('a block that does not divide the range pastes once', () {
      final c = _make([
        ['', '', ''],
        ['', '', ''],
      ]);
      c.pasteTsv('1\t2', _range(0, 0, 1, 2));
      expect(_values(c), [
        ['1', '2', ''],
        ['', '', ''],
      ]);
    });

    test('pasted formulas evaluate', () {
      final c = _make([
        ['2', ''],
      ]);
      c.pasteTsv('=A1*3', _range(0, 1, 0, 1));
      expect(c.displayValueAt(0, 1), '6');
    });

    test('is one undo step, including growth', () {
      final c = _make([
        ['a'],
      ]);
      c.pasteTsv('1\t2\n3\t4', _range(0, 0, 0, 0));
      expect(c.rowCount, 2);
      c.undo();
      expect(_values(c), [
        ['a'],
      ]);
      expect(c.canUndo, false);
      c.redo();
      expect(_values(c), [
        ['1', '2'],
        ['3', '4'],
      ]);
    });

    test('empty text and no selection are no-ops', () {
      final c = _make([
        ['a'],
      ]);
      c.pasteTsv('', _range(0, 0, 0, 0));
      c.pasteTsv('x');
      expect(_values(c), [
        ['a'],
      ]);
      expect(c.canUndo, false);
    });
  });

  group('clearRange', () {
    test('empties every cell in the range as one undo step', () {
      final c = _make([
        ['a', 'b', 'c'],
        ['d', 'e', 'f'],
      ]);
      c.clearRange(_range(0, 1, 1, 2));
      expect(_values(c), [
        ['a', '', ''],
        ['d', '', ''],
      ]);
      c.undo();
      expect(_values(c), [
        ['a', 'b', 'c'],
        ['d', 'e', 'f'],
      ]);
      expect(c.canUndo, false);
    });
  });

  group('fill across a range', () {
    test('fill down copies the top row through the range', () {
      final c = _make([
        ['1', '=A1', 'x'],
        ['', '', 'y'],
        ['', '', 'z'],
        ['k', 'k', 'k'],
      ]);
      c.fillDownRange(_range(0, 0, 2, 1));
      expect(_values(c), [
        ['1', '=A1', 'x'],
        ['1', '=A1', 'y'],
        ['1', '=A1', 'z'],
        ['k', 'k', 'k'],
      ]);
      c.undo();
      expect(c.cellAt(1, 0).value, '');
      expect(c.canUndo, false);
    });

    test('fill right copies the left column through the range', () {
      final c = _make([
        ['a', '', '', 'k'],
        ['b', '', '', 'k'],
      ]);
      c.fillRightRange(_range(0, 0, 1, 2));
      expect(_values(c), [
        ['a', 'a', 'a', 'k'],
        ['b', 'b', 'b', 'k'],
      ]);
    });

    test('a one-row range fills each column to the bottom of the sheet', () {
      final c = _make([
        ['a', 'b', 'c'],
        ['', '', ''],
        ['', '', ''],
      ]);
      c.fillDownRange(_range(0, 0, 0, 1));
      expect(_values(c), [
        ['a', 'b', 'c'],
        ['a', 'b', ''],
        ['a', 'b', ''],
      ]);
    });
  });

  group('deleting a range inside the frozen band', () {
    test('rows shrink the band by how many frozen rows went', () {
      final c = DataSheetController.fromTable(
        DataTable(List.generate(6, (r) => DataRow([DataCell('$r')]))),
        frozenRows: 3,
      );
      addTearDown(c.dispose);
      c.deleteRowAt(2, count: 3);
      expect(c.frozenRows, 2);
      c.deleteRowAt(0, count: 1);
      expect(c.frozenRows, 1);
    });

    test('columns shrink the band by how many frozen columns went', () {
      final c = DataSheetController.fromTable(
        DataTable([DataRow(List.generate(6, (i) => DataCell('$i')))]),
        frozenColumns: 2,
      );
      addTearDown(c.dispose);
      c.deleteColumnAt(0, count: 4);
      expect(c.frozenColumns, 0);
      expect(c.colCount, 2);
    });
  });

  // Read-only mode on [DataSheet] (#3272): selection, keyboard navigation, and
  // copy continue to work while every cell edit, mutating shortcut, and
  // formula-bar edit is blocked and invokes no change callbacks.
  group('read-only mode', () {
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
  });
}
