import 'package:material_ui/material_ui.dart';

import '../../models/activity_item.dart';
import '../../theme/quark_tokens.dart';

/// One event in an `ActivityList`: its glyph, the sentence, and under it the
/// detail, when there is one, and how long ago.
///
/// A part of `ActivityList`, tested through it. The caller keys it. The
/// sentence wraps rather than truncating, since it is the whole record.
class ActivityRow extends StatelessWidget {
  /// Creates the row for [item].
  const ActivityRow({required this.item, super.key});

  /// The event to show.
  final ActivityItem item;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final muted = theme.textTheme.bodySmall?.copyWith(
      color: tokens.mutedForeground,
    );

    return Padding(
      padding: EdgeInsets.symmetric(vertical: tokens.spacingSm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(item.icon),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.text, style: theme.textTheme.bodyMedium),
                if (item.detail.isNotEmpty) Text(item.detail, style: muted),
                Text(item.when, style: muted),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
