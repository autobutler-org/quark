import 'package:material_ui/material_ui.dart';

import '../models/text_diff_line.dart';
import '../theme/quark_tokens.dart';
import 'text_diff_view/text_diff_row.dart';

/// A line diff between two texts: removed lines on a red wash with a `−`,
/// added lines on a green one with a `+`, unchanged context plain, and each
/// folded run of unchanged lines as one "N unchanged lines" row.
///
/// The caller computes [lines]; the view only draws them. A header names the
/// two sides, [beforeLabel] and [afterLabel], and counts what changed. With no
/// lines it says the two are the same. Long lines wrap rather than scroll
/// sideways, so nothing is cut off on a phone.
///
/// The list is lazy and fills its parent, so give it bounded height: a
/// `Scaffold` body or an `Expanded`.
///
/// Key prefixes: `text_diff_view` on the view, `text_diff_line_<index>` on
/// each row, and `text_diff_same` on the no-differences message.
///
/// ```dart
/// TextDiffView(
///   lines: lineDiff(oldText, newText),
///   beforeLabel: 'Oct 9, 2026, 8:00 AM',
///   afterLabel: 'Now',
/// )
/// ```
class TextDiffView extends StatelessWidget {
  /// Creates the view over [lines].
  const TextDiffView({
    required this.lines,
    required this.beforeLabel,
    required this.afterLabel,
    super.key,
  });

  /// The rows to draw, in order.
  final List<TextDiffLine> lines;

  /// What the older side is, such as when that version was saved.
  final String beforeLabel;

  /// What the newer side is, such as "Now".
  final String afterLabel;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final muted = theme.textTheme.bodyMedium?.copyWith(
      color: tokens.secondaryForeground,
    );
    var added = 0;
    var removed = 0;
    for (final line in lines) {
      if (line.kind == TextDiffKind.added) added++;
      if (line.kind == TextDiffKind.removed) removed++;
    }

    return Column(
      key: const ValueKey('text_diff_view'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '− $beforeLabel',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.error,
                ),
              ),
              Text(
                '+ $afterLabel',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: tokens.success,
                ),
              ),
              if (lines.isNotEmpty)
                Text(
                  '${_count(removed, 'line')} removed, $added added',
                  style: muted,
                ),
            ],
          ),
        ),
        Divider(height: 1, color: tokens.border),
        Expanded(
          child: lines.isEmpty
              ? Padding(
                  padding: EdgeInsets.all(tokens.spacingLg),
                  child: Text(
                    'No differences. This version holds the same text as '
                    'the file does now.',
                    key: const ValueKey('text_diff_same'),
                    textAlign: TextAlign.center,
                    style: muted,
                  ),
                )
              : ListView.builder(
                  itemCount: lines.length,
                  itemBuilder: (context, index) => TextDiffRow(
                    key: ValueKey('text_diff_line_$index'),
                    line: lines[index],
                  ),
                ),
        ),
      ],
    );
  }

  static String _count(int n, String noun) =>
      n == 1 ? '1 $noun' : '$n ${noun}s';
}
