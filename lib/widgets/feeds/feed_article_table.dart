import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Parsed row data for [FeedArticleTable].
class FeedTableRowData {
  /// Creates a row of rendered [cells]; [isHeader] tints header cells.
  const FeedTableRowData({required this.cells, required this.isHeader});

  /// Rendered cell widgets in left-to-right order.
  final List<Widget> cells;

  /// Whether this row came from `<thead>` or contains `<th>` cells.
  final bool isHeader;
}

/// Horizontally scrollable bordered data table for sanitized `<table>` nodes in
/// feed articles (#3716).
class FeedArticleTable extends StatelessWidget {
  /// Creates a table widget from pre-rendered [rows] and optional [caption].
  const FeedArticleTable({required this.rows, this.caption, super.key});

  /// Optional `<caption>` widget rendered above the table.
  final Widget? caption;

  /// Table rows; column counts are normalized cleanly to prevent ragged-row errors.
  final List<FeedTableRowData> rows;

  @override
  Widget build(BuildContext context) {
    if (rows.isEmpty && caption == null) {
      return const SizedBox.shrink();
    }
    final tokens = QuarkTokens.of(context);
    var columnCount = 0;
    for (final row in rows) {
      columnCount = math.max(columnCount, row.cells.length);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: tokens.spacingXs,
      children: [
        ?caption,
        if (columnCount > 0)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Table(
              defaultColumnWidth: const IntrinsicColumnWidth(),
              border: TableBorder.all(
                color: tokens.border,
                borderRadius: BorderRadius.circular(tokens.radiusSm),
              ),
              children: [
                for (final row in rows)
                  TableRow(
                    decoration: row.isHeader
                        ? BoxDecoration(color: tokens.sidebar)
                        : null,
                    children: [
                      for (var i = 0; i < columnCount; i++)
                        Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: tokens.spacingSm,
                            vertical: tokens.spacingXs,
                          ),
                          child: i < row.cells.length
                              ? row.cells[i]
                              : const SizedBox.shrink(),
                        ),
                    ],
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
