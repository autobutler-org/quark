import 'dart:convert';

import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart';
import 'package:flutter_test/flutter_test.dart';
// Material ships its own DataTable/DataRow/DataCell — this package's models
// win here.
import 'package:material_ui/material_ui.dart' hide DataCell, DataRow, DataTable;

import '../support/sheet.dart';

DataSheetController _make(List<List<String>> values) {
  final c = sheetOf(values);
  addTearDown(c.dispose);
  return c;
}

/// A [rows] by [cols] sheet whose cells hold `r,c`.
DataSheetController _grid(int rows, int cols) => _make([
  for (var r = 0; r < rows; r++) [for (var c = 0; c < cols; c++) '$r,$c'],
]);

CellRange _range(int top, int left, int bottom, int right) =>
    CellRange(top: top, left: left, bottom: bottom, right: right);

CellRange _cell(int r, int c) => _range(r, c, r, c);

const _bold = CellFormat(bold: true);

/// The formatted cells, keyed `"r,c"`, with the bold ones marked.
Set<String> _boldCells(DataSheetController c) => {
  for (final MapEntry(key: (r, col), value: f) in c.formats.entries)
    if (f.bold) '$r,$col',
};

Future<DataSheetController> _pumpFormatBar(
  WidgetTester tester,
  Size size,
) async {
  setSheetSize(tester, size);
  final controller = sheetOf(const [
    ['1234.5', 'text', '=A1*2'],
    ['0.25', 'b', 'c'],
    ['45658', 'e', 'f'],
  ]);
  addTearDown(controller.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            DataSheetFormatBar(controller: controller),
            Expanded(
              child: DataSheet(controller: controller, table: DataTable([])),
            ),
          ],
        ),
      ),
    ),
  );
  return controller;
}

Finder _key(String key) => find.byKey(ValueKey(key));

/// The text widget inside cell [r],[c].
Text _cellText(WidgetTester tester, int r, int c) => tester.widget<Text>(
  find.descendant(of: _key('r${r}c$c'), matching: find.byType(Text)),
);

/// Opens the format menu on a narrow screen; a no-op on a wide one.
Future<void> _openMenuIfNarrow(WidgetTester tester, Size size) async {
  if (size != narrow) return;
  await tester.tap(_key('format_menu'));
  await tester.pumpAndSettle();
}

/// Opens [submenu]: a toolbar menu button when wide, a submenu of the format
/// menu when narrow.
Future<void> _openSubmenu(
  WidgetTester tester,
  Size size,
  String submenu,
) async {
  await _openMenuIfNarrow(tester, size);
  await tester.tap(_key(submenu));
  await tester.pumpAndSettle();
}

void main() {
  for (final (name, size) in [('narrow', narrow), ('wide', wide)]) {
    group('DataSheetFormatBar ($name)', () {
      testWidgets('is disabled until a cell is selected', (tester) async {
        final c = await _pumpFormatBar(tester, size);
        final control = size == narrow
            ? _key('format_menu')
            : _key('format_bold');
        expect(control, findsOneWidget);
        await tester.tap(control, warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(find.byType(MenuItemButton), findsNothing);
        expect(c.canUndo, isFalse);
        expect(tester.takeException(), isNull);
      });

      testWidgets('bolds the whole range as one undo step', (tester) async {
        final c = await _pumpFormatBar(tester, size);
        c.selection.selectRange(0, 0, 1, 1);
        await tester.pump();
        await _openMenuIfNarrow(tester, size);
        await tester.tap(_key('format_bold'));
        await tester.pumpAndSettle();
        for (final (r, col) in [(0, 0), (0, 1), (1, 0), (1, 1)]) {
          expect(c.formatAt(r, col).bold, isTrue);
        }
        expect(c.formatAt(2, 2).bold, isFalse);
        expect(_cellText(tester, 0, 0).style?.fontWeight, FontWeight.bold);
        c.undo();
        expect(c.formats, isEmpty);
      });

      testWidgets('a screen reader can name every toolbar control', (
        tester,
      ) async {
        final c = await _pumpFormatBar(tester, size);
        c.selection.setHighlighted(0, 0);
        await tester.pump();
        final keys = size == narrow
            ? ['format_menu']
            : [
                'format_bold',
                'format_italic',
                'format_text_color',
                'format_fill',
                'format_align_left',
                'format_align_center',
                'format_align_right',
                'format_number',
                'format_decimals_decrease',
                'format_decimals_increase',
                'format_clear',
              ];
        for (final key in keys) {
          final data = tester.getSemantics(_key(key)).getSemanticsData();
          expect(data.label + data.tooltip, isNotEmpty, reason: key);
        }
        expect(tester.takeException(), isNull);
      });
    });
  }

  group('DataSheetFormatBar actions', () {
    testWidgets('sets a fill and a text color from the palette', (
      tester,
    ) async {
      final c = await _pumpFormatBar(tester, wide);
      c.selection.setHighlighted(0, 1);
      await tester.pump();
      await _openSubmenu(tester, wide, 'format_fill');
      await tester.tap(_key('format_fill_3'));
      await tester.pumpAndSettle();
      expect(
        c.formatAt(0, 1).fillColor,
        DataSheetPalette.fill[3].color.toARGB32(),
      );
      await _openSubmenu(tester, wide, 'format_text_color');
      await tester.tap(_key('format_text_color_1'));
      await tester.pumpAndSettle();
      expect(
        _cellText(tester, 0, 1).style?.color,
        DataSheetPalette.text[1].color,
      );
      await _openSubmenu(tester, wide, 'format_text_color');
      await tester.tap(_key('format_text_color_none'));
      await tester.pumpAndSettle();
      expect(c.formatAt(0, 1).textColor, isNull);
    });

    testWidgets('aligns, and choosing it again restores the default', (
      tester,
    ) async {
      final c = await _pumpFormatBar(tester, wide);
      c.selection.setHighlighted(0, 1);
      await tester.pump();
      Future<void> center() async {
        await tester.tap(_key('format_align_center'));
        await tester.pumpAndSettle();
      }

      await center();
      expect(_cellText(tester, 0, 1).textAlign, TextAlign.center);
      await center();
      expect(c.formatAt(0, 1).align, isNull);
    });

    testWidgets('number formats change what cells show, not their values', (
      tester,
    ) async {
      final c = await _pumpFormatBar(tester, wide);
      c.selection.selectRange(0, 0, 0, 2);
      await tester.pump();
      await _openSubmenu(tester, wide, 'format_number');
      await tester.tap(_key('format_number_currency'));
      await tester.pumpAndSettle();
      expect(find.text(r'$1,234.50'), findsOneWidget);
      expect(find.text(r'$2,469.00'), findsOneWidget);
      expect(find.text('text'), findsOneWidget);
      expect(c.cellAt(0, 0).value, '1234.5');
      expect(c.cellAt(0, 2).value, '=A1*2');

      await tester.tap(_key('format_decimals_decrease'));
      await tester.pumpAndSettle();
      expect(find.text(r'$1,234.5'), findsOneWidget);

      c.selection.setHighlighted(1, 0);
      await tester.pump();
      await _openSubmenu(tester, wide, 'format_number');
      await tester.tap(_key('format_number_percent'));
      await tester.pumpAndSettle();
      expect(find.text('25.00%'), findsOneWidget);

      c.selection.setHighlighted(2, 0);
      await tester.pump();
      await _openSubmenu(tester, wide, 'format_number');
      await tester.tap(_key('format_number_date'));
      await tester.pumpAndSettle();
      expect(find.text('2025-01-01'), findsOneWidget);
    });

    testWidgets('clear formatting keeps the values', (tester) async {
      final c = await _pumpFormatBar(tester, wide);
      c.selection.setHighlighted(0, 0);
      c.applyFormat(
        c.selection.range!,
        (f) => f.withBold(true).withNumberFormat(CellNumberFormat.currency),
      );
      await tester.pump();
      expect(find.text(r'$1,234.50'), findsOneWidget);
      await tester.tap(_key('format_clear'));
      await tester.pumpAndSettle();
      expect(c.formats, isEmpty);
      expect(_cellText(tester, 0, 0).data, '1234.5');
    });
  });

  testWidgets('a fill shows under the cell text', (tester) async {
    final c = await _pumpFormatBar(tester, wide);
    c.applyFormat(
      const CellRange(top: 1, left: 1, bottom: 1, right: 1),
      (f) => f.withFillColor(0xFF10B981),
    );
    await tester.pump();
    final box = tester.widget<Container>(
      find.descendant(of: _key('r1c1'), matching: find.byType(Container)),
    );
    expect((box.decoration as BoxDecoration).color, const Color(0xFF10B981));
  });

  testWidgets('a toggle shows the highlighted cell\'s state', (tester) async {
    final c = await _pumpFormatBar(tester, wide);
    c.applyFormat(
      const CellRange(top: 0, left: 0, bottom: 0, right: 0),
      (f) => f.withItalic(true),
    );
    c.selection.setHighlighted(0, 0);
    await tester.pump();
    expect(tester.widget<IconButton>(_key('format_italic')).isSelected, isTrue);
    c.selection.setHighlighted(0, 1);
    await tester.pump();
    expect(
      tester.widget<IconButton>(_key('format_italic')).isSelected,
      isFalse,
    );
  });

  testWidgets('decimal steps are disabled for automatic and date', (
    tester,
  ) async {
    final c = await _pumpFormatBar(tester, wide);
    c.selection.setHighlighted(0, 0);
    await tester.pump();
    expect(
      tester.widget<IconButton>(_key('format_decimals_increase')).onPressed,
      isNull,
    );
  });

  group('applyFormat', () {
    test('formats every cell in the range as one undo step', () {
      final c = _grid(3, 3);
      c.applyFormat(_range(0, 0, 1, 1), (f) => f.withBold(true));
      expect(_boldCells(c), {'0,0', '0,1', '1,0', '1,1'});
      expect(c.formatAt(2, 2), CellFormat.plain);
      c.undo();
      expect(c.formats, isEmpty);
      c.redo();
      expect(_boldCells(c), hasLength(4));
    });

    test('keeps each cell\'s other fields', () {
      final c = _grid(1, 2);
      c.applyFormat(_cell(0, 0), (f) => f.withItalic(true));
      c.applyFormat(_range(0, 0, 0, 1), (f) => f.withBold(true));
      expect(c.formatAt(0, 0), const CellFormat(bold: true, italic: true));
      expect(c.formatAt(0, 1), _bold);
    });

    test('records no undo step when nothing changes', () {
      final c = _grid(2, 2);
      c.applyFormat(_cell(0, 0), (f) => f.withBold(false));
      expect(c.canUndo, isFalse);
    });

    test('a format that becomes plain is dropped, keeping storage sparse', () {
      final c = _grid(2, 2);
      c.applyFormat(_cell(0, 0), (f) => f.withBold(true));
      c.applyFormat(_cell(0, 0), (f) => f.withBold(false));
      expect(c.formats, isEmpty);
    });

    test('skips rows a filter hides', () {
      final c = _make([
        ['keep'],
        ['drop'],
        ['keep'],
      ]);
      c.setColumnFilter(0, const ColumnFilter(hiddenValues: {'drop'}));
      c.applyFormat(_range(0, 0, 2, 0), (f) => f.withBold(true));
      expect(_boldCells(c), {'0,0', '2,0'});
    });

    test('clearFormats removes formats and keeps values', () {
      final c = _grid(2, 2);
      c.applyFormat(_range(0, 0, 1, 1), (f) => f.withBold(true));
      c.clearFormats(_range(0, 0, 0, 1));
      expect(_boldCells(c), {'1,0', '1,1'});
      expect(c.cellAt(0, 0).value, '0,0');
    });
  });

  group('number formats', () {
    test('change the display, never the value or the formulas reading it', () {
      final c = _make([
        ['0.25', '=A1*2'],
      ]);
      c.applyFormat(
        _cell(0, 0),
        (f) => f.withNumberFormat(CellNumberFormat.percent),
      );
      expect(c.cellAt(0, 0).value, '0.25');
      expect(c.displayValueAt(0, 0), '0.25');
      expect(c.formattedValueAt(0, 0), '25.00%');
      expect(c.displayValueAt(0, 1), '0.5');
      expect(c.formattedValueAt(0, 1), '0.5');
    });

    test('apply to a formula\'s result', () {
      final c = _make([
        ['1000', '=A1*2'],
      ]);
      c.applyFormat(
        _cell(0, 1),
        (f) => f.withNumberFormat(CellNumberFormat.currency),
      );
      expect(c.formattedValueAt(0, 1), r'$2,000.00');
      expect(c.cellAt(0, 1).value, '=A1*2');
    });

    test('sort and filters read the raw value', () {
      final c = _make([
        ['10'],
        ['9'],
      ]);
      c.applyFormat(
        _range(0, 0, 1, 0),
        (f) => f.withNumberFormat(CellNumberFormat.currency),
      );
      c.sortByColumn(0);
      expect(c.cellAt(0, 0).value, '9');
      c.setColumnFilter(
        0,
        const ColumnFilter(
          condition: FilterCondition(FilterConditionKind.greaterThan, '9.5'),
        ),
      );
      expect(c.visibleRows, [1]);
    });
  });

  group('formats follow their cells', () {
    test('inserting a row moves the formats below it down', () {
      final c = _grid(3, 1);
      c.applyFormat(_cell(1, 0), (f) => f.withBold(true));
      c.insertRowAt(1);
      expect(_boldCells(c), {'2,0'});
      c.undo();
      expect(_boldCells(c), {'1,0'});
    });

    test('deleting rows drops their formats and moves the rest up', () {
      final c = _grid(4, 1);
      c.applyFormat(_cell(1, 0), (f) => f.withBold(true));
      c.applyFormat(_cell(3, 0), (f) => f.withBold(true));
      c.deleteRowAt(0, count: 2);
      expect(_boldCells(c), {'1,0'});
    });

    test('inserting and deleting columns move formats sideways', () {
      final c = _grid(1, 4);
      c.applyFormat(_cell(0, 2), (f) => f.withBold(true));
      c.insertColumnAt(0);
      expect(_boldCells(c), {'0,3'});
      c.deleteColumnAt(0, count: 2);
      expect(_boldCells(c), {'0,1'});
      c.deleteColumnAt(1);
      expect(c.formats, isEmpty);
    });

    test('duplicating a row or column copies its formats', () {
      final c = _grid(2, 2);
      c.applyFormat(_cell(0, 0), (f) => f.withBold(true));
      c.duplicateRow(0);
      expect(_boldCells(c), {'0,0', '1,0'});
      c.duplicateColumn(0);
      expect(_boldCells(c), {'0,0', '0,1', '1,0', '1,1'});
    });

    test('sorting carries each row\'s formats with it', () {
      final c = _make([
        ['b'],
        ['c'],
        ['a'],
      ]);
      c.applyFormat(_cell(1, 0), (f) => f.withBold(true));
      c.sortByColumn(0);
      expect(c.cellAt(2, 0).value, 'c');
      expect(_boldCells(c), {'2,0'});
    });

    test('removing duplicate rows moves formats with the rows kept', () {
      final c = _make([
        ['a'],
        ['a'],
        ['b'],
      ]);
      c.applyFormat(_cell(2, 0), (f) => f.withBold(true));
      c.removeDuplicateRows();
      expect(_boldCells(c), {'1,0'});
    });

    test('filters leave formats on their rows', () {
      final c = _make([
        ['keep'],
        ['drop'],
      ]);
      c.applyFormat(_cell(1, 0), (f) => f.withBold(true));
      c.setColumnFilter(0, const ColumnFilter(hiddenValues: {'drop'}));
      c.clearFilters();
      expect(_boldCells(c), {'1,0'});
    });

    test('importing CSV clears every format', () {
      final c = _grid(2, 2);
      c.applyFormat(_cell(0, 0), (f) => f.withBold(true));
      c.loadFromCsv('x,y');
      expect(c.formats, isEmpty);
    });
  });

  group('copy and paste', () {
    test('pasting this sheet\'s copy brings the formats along', () {
      final c = _grid(4, 2);
      c.applyFormat(_cell(0, 0), (f) => f.withBold(true));
      c.applyFormat(_cell(0, 1), (f) => f.withFillColor(0xFF10B981));
      final tsv = c.copyRange(_range(0, 0, 0, 1));
      c.pasteTsv(tsv, _range(2, 0, 3, 1));
      expect(c.cellAt(3, 1).value, '0,1');
      expect(c.formatAt(2, 0), _bold);
      expect(c.formatAt(3, 0), _bold);
      expect(c.formatAt(3, 1).fillColor, 0xFF10B981);
      c.undo();
      expect(_boldCells(c), {'0,0'});
    });

    test('a plain source cell clears the target\'s format', () {
      final c = _grid(2, 1);
      c.applyFormat(_cell(1, 0), (f) => f.withBold(true));
      c.pasteTsv(c.copyRange(_cell(0, 0)), _cell(1, 0));
      expect(c.formats, isEmpty);
    });

    test('text from elsewhere pastes values only', () {
      final c = _grid(2, 1);
      c.applyFormat(_cell(0, 0), (f) => f.withBold(true));
      c.copyRange(_cell(0, 0));
      c.pasteTsv('other', _cell(1, 0));
      expect(c.cellAt(1, 0).value, 'other');
      expect(_boldCells(c), {'0,0'});
    });

    test('cut moves values and formats', () async {
      final c = _grid(2, 1);
      c.applyFormat(_cell(0, 0), (f) => f.withBold(true));
      String? board;
      final clipboard = DataSheetClipboard(
        read: () async => board,
        write: (text) async => board = text,
      );
      await clipboard.cutSelection(c, _cell(0, 0));
      expect(c.cellAt(0, 0).value, '');
      expect(c.formats, isEmpty);
      await clipboard.pasteIntoSelection(c, _cell(1, 0));
      expect(c.cellAt(1, 0).value, '0,0');
      expect(_boldCells(c), {'1,0'});
    });

    test('Delete keeps formats', () {
      final c = _grid(1, 1);
      c.applyFormat(_cell(0, 0), (f) => f.withBold(true));
      c.clearRange(_cell(0, 0));
      expect(c.cellAt(0, 0).value, '');
      expect(_boldCells(c), {'0,0'});
    });
  });

  group('persistence', () {
    test('formats round-trip through the saved layout', () {
      final c = _grid(2, 2);
      c.applyFormat(
        _cell(1, 1),
        (f) => f
            .withBold(true)
            .withAlign(CellAlign.right)
            .withNumberFormat(CellNumberFormat.currency)
            .withDecimals(0),
      );
      final saved = jsonDecode(jsonEncode(c.layoutToJson())) as Map;
      expect(saved['formats'], [
        {
          'row': 1,
          'col': 1,
          'bold': true,
          'align': 'right',
          'numberFormat': 'currency',
          'decimals': 0,
        },
      ]);
      final loaded = DataSheetController.fromLayoutJson(
        DataTable([
          DataRow([DataCell('a'), DataCell('b')]),
          DataRow([DataCell('c'), DataCell('5')]),
        ]),
        saved.cast<String, dynamic>(),
      );
      addTearDown(loaded.dispose);
      expect(loaded.formatAt(1, 1), c.formatAt(1, 1));
      expect(loaded.formattedValueAt(1, 1), r'$5');
    });

    test('a sheet saved before formats existed loads unformatted', () {
      final c = DataSheetController.fromLayoutJson(
        DataTable([
          DataRow([DataCell('1')]),
        ]),
        {
          'columnWidths': [100],
          'frozenRows': 0,
        },
      );
      addTearDown(c.dispose);
      expect(c.formats, isEmpty);
      expect(c.formattedValueAt(0, 0), '1');
    });

    test('unreadable and out-of-range entries are skipped', () {
      final c = DataSheetController.fromLayoutJson(
        DataTable([
          DataRow([DataCell('1')]),
        ]),
        {
          'formats': [
            'bold',
            {'row': 'x', 'col': 0, 'bold': true},
            {'row': 5, 'col': 0, 'bold': true},
            {'row': 0, 'col': 0},
            {'row': 0, 'col': 0, 'italic': true, 'align': 'sideways'},
          ],
        },
      );
      addTearDown(c.dispose);
      expect(c.formats, {(0, 0): const CellFormat(italic: true)});
    });

    test('a non-list formats value loads unformatted', () {
      final c = DataSheetController.fromLayoutJson(
        DataTable([
          DataRow([DataCell('1')]),
        ]),
        {'formats': 'oops'},
      );
      addTearDown(c.dispose);
      expect(c.formats, isEmpty);
    });
  });
}
