import 'package:material_ui/material_ui.dart';

import '../../models/text_diff_line.dart';
import '../../theme/quark_tokens.dart';

/// One row of a `TextDiffView`: a line number gutter, the `+`, `−` or blank
/// marker, and the line in a monospace face on a wash that says which side
/// holds it. A gap row reads "N unchanged lines" instead.
///
/// The marker is part of the text, so a screen reader and a copy both carry
/// it, not only the color.
class TextDiffRow extends StatelessWidget {
  /// Creates the row for [line].
  const TextDiffRow({required this.line, super.key});

  /// The line this row draws.
  final TextDiffLine line;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(
      color: tokens.secondaryForeground,
    );

    if (line.kind == TextDiffKind.skipped) {
      final n = line.skipped;
      return Container(
        color: tokens.border.withValues(alpha: 0.3),
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingXs,
        ),
        child: Text(
          n == 1 ? '1 unchanged line' : '$n unchanged lines',
          style: small,
        ),
      );
    }

    final (marker, accent) = switch (line.kind) {
      TextDiffKind.added => ('+', tokens.success),
      TextDiffKind.removed => ('−', tokens.error),
      _ => (' ', null),
    };
    final number = line.newNumber ?? line.oldNumber;

    return Container(
      color: accent?.withValues(alpha: 0.14),
      padding: EdgeInsets.symmetric(horizontal: tokens.spacingSm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 40,
            child: Text(
              number == null ? '' : '$number',
              textAlign: TextAlign.end,
              style: small?.copyWith(fontFamily: 'monospace'),
            ),
          ),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Text(
              '$marker ${line.text}',
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: 'monospace',
                color: accent ?? tokens.foreground,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
