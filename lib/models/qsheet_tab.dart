import 'dart:convert';

import 'package:data_table/data_sheet.dart';
import 'package:data_table/data_table.dart';
import 'package:quark/utils/sheet_config.dart';

/// One sheet of a `.qsheet` workbook: its name, its cells, and the controller
/// holding its layout (column widths, row heights, frozen panes).
///
/// A `.qsheet` is `{"tabs": [{"name", "data", ...layout}]}`. The editor and a
/// version preview both read it through [decodeAll], so they draw the same
/// sheets from the same bytes.
class QsheetTab {
  /// A sheet called [name] over [table], laid out by [controller].
  QsheetTab({
    required this.name,
    required this.table,
    required this.controller,
  });

  /// Reads one tab from its saved form. An empty sheet opens as a blank grid,
  /// not a single cell (#2779), and a sheet saved without sizes or freeze
  /// loads with the defaults.
  factory QsheetTab.fromJson(Map<String, dynamic> tabMap) {
    final table = DataTable.fromJson(
      tabMap['data'] as Map<String, dynamic>? ?? {},
    );
    if (table.rows.isEmpty) {
      table.rows.addAll(
        List.generate(
          SheetConfig.startingRows,
          (_) => DataRow(
            List.generate(SheetConfig.startingColumns, (_) => DataCell('')),
          ),
        ),
      );
    }
    return QsheetTab(
      name: (tabMap['name'] as String?) ?? 'Sheet',
      table: table,
      controller: DataSheetController.fromLayoutJson(table, tabMap),
    );
  }

  /// A blank sheet called [name].
  factory QsheetTab.empty(String name) => QsheetTab.fromJson({'name': name});

  /// Every tab of the workbook in [bytes], in order. Empty bytes, or a
  /// workbook with no tabs, read as one blank "Sheet 1". Throws a
  /// [FormatException] on bytes that are not a workbook.
  static List<QsheetTab> decodeAll(List<int>? bytes) {
    if (bytes == null || bytes.isEmpty) return [QsheetTab.empty('Sheet 1')];
    final root = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>? ?? {};
    final tabs = root['tabs'] as List<dynamic>? ?? [];
    if (tabs.isEmpty) return [QsheetTab.empty('Sheet 1')];
    return [
      for (final tab in tabs) QsheetTab.fromJson(tab as Map<String, dynamic>),
    ];
  }

  /// The sheet's name, which the editor can change.
  String name;

  /// The sheet's cells.
  final DataTable table;

  /// The sheet's layout and selection.
  final DataSheetController controller;

  /// Lets go of [controller].
  void dispose() => controller.dispose();

  /// The tab's saved form, the inverse of [QsheetTab.fromJson], with each
  /// formula's result beside it for the Quark's Excel export (#5892).
  Map<String, dynamic> toJson() => {
    'name': name,
    'data': table.toJson(),
    ...controller.layoutToJson(),
    'results': controller.resultsToJson(),
  };
}
