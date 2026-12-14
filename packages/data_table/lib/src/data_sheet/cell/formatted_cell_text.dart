import 'package:material_ui/material_ui.dart';

import '../../models/cell_format.dart';
import 'heading/heading_cells.dart' show kPhoneFontSize;

/// A cell's shown text in its [CellFormat]: bold, italic, text color and
/// alignment. [text] is already in the cell's number format. A formula error
/// shows as a `FormulaErrorChip` instead.
///
/// With [phoneLayout] the text is [kPhoneFontSize] and sits on one line,
/// centered top to bottom, and a cell with no alignment of its own puts a
/// number ([isNumber]) on the right, as Google Sheets and Excel do. A number too wide for its column
/// shrinks to fit rather than being cut off.
class FormattedCellText extends StatelessWidget {
  /// The text to show, already number-formatted.
  final String text;

  /// The cell's format.
  final CellFormat format;

  /// Whether the cell's value is a number, which [phoneLayout] aligns right.
  final bool isNumber;

  /// Whether the grid is laid out for a phone.
  final bool phoneLayout;

  const FormattedCellText({
    super.key,
    required this.text,
    required this.format,
    this.isNumber = false,
    this.phoneLayout = false,
  });

  @override
  Widget build(BuildContext context) {
    final color = format.textColor == null ? null : Color(format.textColor!);
    final align =
        format.align ??
        (phoneLayout && isNumber ? CellAlign.right : CellAlign.left);
    final label = Text(
      text,
      textAlign: switch (align) {
        CellAlign.center => TextAlign.center,
        CellAlign.right => TextAlign.right,
        CellAlign.left => TextAlign.left,
      },
      maxLines: phoneLayout ? 1 : null,
      softWrap: !phoneLayout,
      style: TextStyle(
        color: color,
        fontWeight: format.bold ? FontWeight.bold : null,
        fontStyle: format.italic ? FontStyle.italic : null,
        fontSize: phoneLayout ? kPhoneFontSize : null,
      ),
    );
    if (!phoneLayout) return label;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Align(
        alignment: switch (align) {
          CellAlign.center => Alignment.center,
          CellAlign.right => Alignment.centerRight,
          CellAlign.left => Alignment.centerLeft,
        },
        child: isNumber
            ? FittedBox(fit: BoxFit.scaleDown, child: label)
            : label,
      ),
    );
  }
}
