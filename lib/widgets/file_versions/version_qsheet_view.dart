import 'dart:typed_data';

import 'package:data_table/data_sheet.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/models/qsheet_tab.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A saved version of a `.qsheet` in the spreadsheet editor's grid, read-only
/// (#4715): a [DataSheet] per tab with a [SheetTabStrip.readOnly] under it to
/// switch between them.
///
/// The grid scrolls, selects and copies as it does in the editor, with no
/// formula bar, and a typed cell edit is refused. The view holds only the
/// version's [bytes] and has no save, so nothing done in the grid reaches
/// the file. Bytes that are not a workbook show one blank sheet.
///
/// Key prefixes: the tab strip's `sheet_tab_<index>`.
class VersionQsheetView extends StatefulWidget {
  /// Draws the `.qsheet` in [bytes].
  const VersionQsheetView({required this.bytes, super.key});

  /// The workbook, as the `.qsheet` file holds it.
  final Uint8List bytes;

  @override
  State<VersionQsheetView> createState() => _VersionQsheetViewState();
}

class _VersionQsheetViewState extends State<VersionQsheetView> {
  late final List<QsheetTab> _tabs = _decode(widget.bytes);
  int _selected = 0;

  static List<QsheetTab> _decode(Uint8List bytes) {
    try {
      return QsheetTab.decodeAll(bytes);
    } on FormatException {
      return QsheetTab.decodeAll(null);
    } on TypeError {
      return QsheetTab.decodeAll(null);
    }
  }

  @override
  void dispose() {
    for (final tab in _tabs) {
      tab.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tab = _tabs[_selected];
    return Column(
      children: [
        Expanded(
          child: DataSheet(
            key: ObjectKey(tab),
            controller: tab.controller,
            table: tab.table,
            beforeCellValueChanged: (_, _, _) => false,
            showFormulaBar: false,
            phoneLayout: QuarkAppBar.isCompact(context),
          ),
        ),
        SheetTabStrip.readOnly(
          tabNames: [for (final tab in _tabs) tab.name],
          selectedIndex: _selected,
          onSelect: (index) => setState(() => _selected = index),
        ),
      ],
    );
  }
}
