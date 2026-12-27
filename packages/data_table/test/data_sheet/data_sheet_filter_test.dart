import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart';
import 'package:data_table/src/data_sheet/cell/heading/heading_cells.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' hide DataCell, DataRow, DataTable;

import '../support/sheet.dart';

/// A sheet with a header row and one row per entry of [values], each holding
/// its row number in column A and the value in column B.
DataSheetController _sheet(List<String> values, {int frozenRows = 1}) {
  final c = DataSheetController.fromTable(
    tableOf([
      ['#', 'Item'],
      for (var i = 0; i < values.length; i++) ['${i + 1}', values[i]],
    ]),
    frozenRows: frozenRows,
  );
  addTearDown(c.dispose);
  return c;
}

/// Column B of rows 1–6, under a frozen header row.
const _fruit = ['apple', 'pear', 'apple', '', 'fig', '12'];

Future<DataSheetController> _pumpFilterSheet(WidgetTester tester, Size size) =>
    pumpSheet(
      tester,
      table: tableOf([
        ['#', 'Fruit'],
        for (var i = 0; i < _fruit.length; i++) ['${i + 1}', _fruit[i]],
      ]),
      size: size,
      controlBar: true,
      frozenRows: 1,
    );

Finder _key(String key) => find.byKey(ValueKey(key));

Future<void> _tap(WidgetTester tester, String key) async {
  await tester.ensureVisible(_key(key));
  await tester.tap(_key(key));
  await tester.pumpAndSettle();
}

void main() {
  group('ColumnFilter', () {
    test('hides unchecked values and treats whitespace as blank', () {
      const f = ColumnFilter(hiddenValues: {'b', ''});
      expect(f.accepts('a'), isTrue);
      expect(f.accepts('b'), isFalse);
      expect(f.accepts(''), isFalse);
      expect(f.accepts('   '), isFalse);
      expect(f.isActive, isTrue);
      expect(const ColumnFilter().isActive, isFalse);
    });

    test('text conditions ignore case', () {
      bool m(FilterConditionKind k, String operand, String v) =>
          ColumnFilter(condition: FilterCondition(k, operand)).accepts(v);
      expect(m(FilterConditionKind.contains, 'APP', 'apple'), isTrue);
      expect(m(FilterConditionKind.contains, 'x', 'apple'), isFalse);
      expect(m(FilterConditionKind.doesNotContain, 'x', 'apple'), isTrue);
      expect(m(FilterConditionKind.equals, 'Apple', 'apple'), isTrue);
    });

    test('number conditions compare numerically and reject text', () {
      bool m(FilterConditionKind k, String operand, String v) =>
          ColumnFilter(condition: FilterCondition(k, operand)).accepts(v);
      expect(m(FilterConditionKind.greaterThan, '9', '10'), isTrue);
      expect(m(FilterConditionKind.greaterThan, '10', '9'), isFalse);
      expect(m(FilterConditionKind.lessThan, '10', '9.5'), isTrue);
      expect(m(FilterConditionKind.lessThan, '10', 'abc'), isFalse);
      expect(m(FilterConditionKind.equals, '2', '2.0'), isTrue);
    });

    test('round-trips through JSON and skips what it cannot read', () {
      const f = ColumnFilter(
        hiddenValues: {'a', ''},
        condition: FilterCondition(FilterConditionKind.greaterThan, '3'),
      );
      expect(ColumnFilter.fromJson(f.toJson()), f);
      expect(ColumnFilter.fromJson('nope'), isNull);
      expect(
        ColumnFilter.fromJson({
          'hidden': [1, 'x'],
          'condition': {'kind': 'unknown', 'value': 'y'},
        }),
        const ColumnFilter(hiddenValues: {'x'}),
      );
    });
  });

  group('filtering rows', () {
    test('hides rows without deleting them and keeps their indexes', () {
      final c = _sheet(['apple', 'pear', 'apple', '']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'pear', ''}));

      expect(c.rowCount, 5);
      expect(c.visibleRows, [0, 1, 3]);
      expect(c.isRowHidden(2), isTrue);
      expect(c.isRowHidden(4), isTrue);
      expect(c.cellAt(2, 1).value, 'pear');
      expect(c.hasFilters, isTrue);
    });

    test('never hides frozen header rows', () {
      final c = _sheet(['a', 'b']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'Item', 'a'}));
      expect(c.visibleRows, [0, 2]);
    });

    test('filters on every filtered column at once', () {
      final c = _sheet(['a', 'b', 'a']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
      c.setColumnFilter(
        0,
        const ColumnFilter(
          condition: FilterCondition(FilterConditionKind.greaterThan, '1'),
        ),
      );
      expect(c.visibleRows, [0, 3]);
    });

    test('lists the column values below the frozen rows, blank included', () {
      final c = _sheet(['pear', 'apple', '', 'pear', '10', '9']);
      expect(c.filterValuesFor(1), ['9', '10', 'apple', 'pear', '']);
    });

    test(
      'an inactive filter clears the column, and Clear filters clears all',
      () {
        final c = _sheet(['a', 'b']);
        c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
        c.setColumnFilter(1, const ColumnFilter());
        expect(c.hasFilters, isFalse);
        expect(c.visibleRows, [0, 1, 2]);

        c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
        c.setColumnFilter(0, const ColumnFilter(hiddenValues: {'1'}));
        c.clearFilters();
        expect(c.filters, isEmpty);
        expect(c.visibleRows, [0, 1, 2]);
      },
    );

    test('setting and clearing a filter are undoable', () {
      final c = _sheet(['a', 'b']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
      c.undo();
      expect(c.hasFilters, isFalse);
      expect(c.visibleRows, [0, 1, 2]);
      c.redo();
      expect(c.visibleRows, [0, 1]);
    });

    test('an edited row stays visible until the filters change', () {
      final c = _sheet(['a', 'b']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
      c.updateCell(1, 1, DataCell('b'));
      expect(c.visibleRows, [0, 1]);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b', 'x'}));
      expect(c.visibleRows, [0]);
    });

    test('clears a selection that lands on a hidden row', () {
      final c = _sheet(['a', 'b']);
      c.selection.setHighlighted(2, 1);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
      expect(c.selection.hasHighlight, isFalse);
    });

    test('steps over hidden rows', () {
      final c = _sheet(['a', 'b', 'b', 'a']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
      expect(c.nextVisibleRow(1, 1), 4);
      expect(c.nextVisibleRow(4, -1), 1);
      expect(c.nextVisibleRow(4, 1), 4);
    });
  });

  group('range operations skip hidden rows', () {
    late DataSheetController c;
    setUp(() {
      c = _sheet(['a', 'b', 'a', 'b', 'a']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
    });

    CellRange all() => CellRange(top: 1, left: 0, bottom: 5, right: 1);

    test('copy takes only visible rows', () {
      expect(c.rangeToTsv(all()), '1\ta\n3\ta\n5\ta');
    });

    test('clear leaves hidden rows alone', () {
      c.clearRange(all());
      expect(c.cellAt(2, 1).value, 'b');
      expect(c.cellAt(1, 1).value, '');
      expect(c.cellAt(5, 0).value, '');
    });

    test('paste writes consecutive visible rows', () {
      c.pasteValues(CellRange(top: 1, left: 0, bottom: 1, right: 0), [
        ['x'],
        ['y'],
      ]);
      expect(c.cellAt(1, 0).value, 'x');
      expect(c.cellAt(2, 0).value, '2');
      expect(c.cellAt(3, 0).value, 'y');
      expect(
        c.selection.range,
        CellRange(top: 1, left: 0, bottom: 3, right: 0),
      );
    });

    test('a single pasted value fills every visible row of the target', () {
      c.pasteValues(all(), [
        ['z'],
      ]);
      expect(
        [for (var r = 1; r <= 5; r++) c.cellAt(r, 0).value],
        ['z', '2', 'z', '4', 'z'],
      );
    });

    test('paste past the last visible row grows the sheet', () {
      c.pasteValues(CellRange(top: 5, left: 0, bottom: 5, right: 0), [
        ['p'],
        ['q'],
      ]);
      expect(c.rowCount, 7);
      expect(c.cellAt(6, 0).value, 'q');
      expect(c.isRowHidden(6), isFalse);
    });

    test(
      'fill down copies the first visible row to the other visible ones',
      () {
        c.updateCell(1, 0, DataCell('top'));
        c.fillDownRange(all());
        expect(
          [for (var r = 1; r <= 5; r++) c.cellAt(r, 0).value],
          ['top', '2', 'top', '4', 'top'],
        );
      },
    );

    test('delete row removes only the visible rows in the range', () {
      c.deleteRowAt(1, count: 5);
      expect(c.rowCount, 3);
      expect(c.cellAt(1, 1).value, 'b');
      expect(c.cellAt(2, 1).value, 'b');
      expect(c.visibleRows, [0]);
    });
  });

  group('structure keeps filters on their columns and rows', () {
    test('inserted rows are visible and hidden rows move with the insert', () {
      final c = _sheet(['a', 'b']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b', ''}));
      c.insertRowAt(1);
      expect(c.visibleRows, [0, 1, 2]);
      expect(c.isRowHidden(3), isTrue);
    });

    test('a column insert or delete moves the filter with its column', () {
      final c = _sheet(['a', 'b']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
      c.insertColumnAt(0);
      expect(c.filterFor(2), isNotNull);
      expect(c.filterFor(1), isNull);
      c.deleteColumnAt(0);
      expect(c.filterFor(1), isNotNull);
      c.deleteColumnAt(1);
      expect(c.hasFilters, isFalse);
      expect(c.visibleRows, [0, 1, 2]);
    });

    test('sort carries hidden rows with their data', () {
      final c = _sheet(['b', 'a', 'c']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'a'}));
      c.sortByColumn(0, ascending: false);
      // Rows sorted by column A descending: header '#' is text, so it sorts
      // with the rest; find the hidden row by its value instead.
      final hidden = [
        for (var r = 0; r < c.rowCount; r++)
          if (c.isRowHidden(r)) c.cellAt(r, 1).value,
      ];
      expect(hidden, ['a']);
    });

    test('importing CSV clears the filters', () {
      final c = _sheet(['a', 'b']);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'b'}));
      c.loadFromCsv('x,y\nb,b');
      expect(c.hasFilters, isFalse);
      expect(c.visibleRows, [0, 1]);
    });
  });

  group('persistence', () {
    DataTable table() => DataTable([
      DataRow([DataCell('h')]),
      DataRow([DataCell('a')]),
      DataRow([DataCell('b')]),
    ]);

    test('filters round-trip through the layout JSON', () {
      final c = DataSheetController.fromTable(table(), frozenRows: 1);
      addTearDown(c.dispose);
      c.setColumnFilter(0, const ColumnFilter(hiddenValues: {'b'}));
      final json = c.layoutToJson();

      final copy = DataSheetController.fromLayoutJson(table(), json);
      addTearDown(copy.dispose);
      expect(copy.filterFor(0), const ColumnFilter(hiddenValues: {'b'}));
      expect(copy.visibleRows, [0, 1]);
    });

    test('a sheet saved before filters loads with none', () {
      final c = DataSheetController.fromLayoutJson(table(), {
        'columnWidths': [120],
        'frozenRows': 1,
      });
      addTearDown(c.dispose);
      expect(c.hasFilters, isFalse);
      expect(c.visibleRows, [0, 1, 2]);
    });

    test('broken or out-of-range filter entries are skipped', () {
      final c = DataSheetController.fromLayoutJson(table(), {
        'filters': [
          'junk',
          {
            'column': 7,
            'hidden': ['a'],
          },
          {'column': 'x'},
          {
            'column': 0,
            'hidden': ['a'],
          },
        ],
      });
      addTearDown(c.dispose);
      expect(c.filters.keys, [0]);
      expect(c.visibleRows, [0, 2]);
    });
  });

  group('column filter widget', () {
    const size = wide;

    testWidgets('the header funnel filters rows by value', (tester) async {
      final c = await _pumpFilterSheet(tester, size);
      await _tap(tester, 'col_filter_1');
      expect(_key('column_filter_popover'), findsOneWidget);
      expect(find.text('Filter column B'), findsOneWidget);
      expect(find.text('(Blanks)'), findsOneWidget);

      await _tap(tester, 'column_filter_value_apple');
      await _tap(tester, 'column_filter_blanks');
      await _tap(tester, 'column_filter_apply');

      expect(_key('column_filter_popover'), findsNothing);
      expect(c.filterFor(1), const ColumnFilter(hiddenValues: {'apple', ''}));
      // Hidden rows leave the grid; the rest keep their numbers.
      expect(_key('r1c1'), findsNothing);
      expect(_key('row_num_1'), findsNothing);
      expect(_key('r2c1'), findsOneWidget);
      expect(_key('row_num_2'), findsOneWidget);
      expect(_key('r4c1'), findsNothing);
      expect(_key('r5c1'), findsOneWidget);
      expect(c.rowCount, 7);

      final header = tester.widget<ColumnHeaderCell>(_key('col_header_1'));
      expect(header.isFiltered, isTrue);
      expect(header.filterTooltip, contains('4 of 7 rows shown'));
      expect(tester.takeException(), isNull);
    });

    testWidgets('search narrows the list and Select all follows it', (
      tester,
    ) async {
      final c = await _pumpFilterSheet(tester, size);
      await _tap(tester, 'col_filter_1');
      await tester.enterText(_key('column_filter_search'), 'ap');
      await tester.pumpAndSettle();
      expect(_key('column_filter_value_apple'), findsOneWidget);
      expect(_key('column_filter_value_pear'), findsNothing);

      await _tap(tester, 'column_filter_select_all');
      await _tap(tester, 'column_filter_apply');
      expect(c.filterFor(1), const ColumnFilter(hiddenValues: {'apple'}));
    });

    testWidgets('a condition filters by number', (tester) async {
      final c = await _pumpFilterSheet(tester, size);
      await _tap(tester, 'col_filter_0');
      await _tap(tester, 'column_filter_condition');
      await tester.tap(find.text('Greater than').last);
      await tester.pumpAndSettle();
      await tester.enterText(_key('column_filter_condition_value'), '4');
      await _tap(tester, 'column_filter_apply');

      expect(c.visibleRows, [0, 5, 6]);
    });

    testWidgets('Cancel and tapping outside leave the filter alone', (
      tester,
    ) async {
      final c = await _pumpFilterSheet(tester, size);
      await _tap(tester, 'col_filter_1');
      await _tap(tester, 'column_filter_value_pear');
      await _tap(tester, 'column_filter_cancel');
      expect(c.hasFilters, isFalse);

      await _tap(tester, 'col_filter_1');
      await tester.tapAt(Offset(size.width - 4, size.height - 4));
      await tester.pumpAndSettle();
      expect(_key('column_filter_popover'), findsNothing);
      expect(c.hasFilters, isFalse);
    });

    testWidgets('Clear filters in the control bar shows every row again', (
      tester,
    ) async {
      final c = await _pumpFilterSheet(tester, size);
      expect(
        tester.widget<IconButton>(_key('data_sheet_clear_filters')).onPressed,
        isNull,
      );
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'pear'}));
      c.setColumnFilter(0, const ColumnFilter(hiddenValues: {'1'}));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(Badge), matching: find.text('2')),
        findsOneWidget,
      );

      await _tap(tester, 'data_sheet_clear_filters');
      expect(c.hasFilters, isFalse);
      expect(_key('r2c1'), findsOneWidget);
    });

    testWidgets('the control bar opens the selected column\'s filter', (
      tester,
    ) async {
      final c = await _pumpFilterSheet(tester, size);
      c.selection.setHighlighted(2, 1);
      await tester.pumpAndSettle();
      await _tap(tester, 'data_sheet_filter');
      expect(find.text('Filter column B'), findsOneWidget);
    });

    testWidgets('arrow keys step over hidden rows', (tester) async {
      final c = await _pumpFilterSheet(tester, size);
      c.setColumnFilter(1, const ColumnFilter(hiddenValues: {'pear'}));
      await tester.pumpAndSettle();
      await tester.tap(_key('r1c0'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(c.selection.highlightedRow, 3);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(c.selection.highlightedRow, 1);
    });

    for (final (name, viewport) in [('narrow', narrow), ('wide', wide)]) {
      testWidgets('the popover stays inside the screen ($name)', (
        tester,
      ) async {
        await _pumpFilterSheet(tester, viewport);
        await _tap(tester, 'col_filter_1');
        final rect = tester.getRect(_key('column_filter_popover'));
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(viewport.width));
        expect(rect.bottom, lessThanOrEqualTo(viewport.height));
        expect(tester.takeException(), isNull);
      });
    }
  });
}
