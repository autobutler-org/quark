import 'package:material_ui/material_ui.dart';

import '../../models/calendar_event_item.dart';
import '../../theme/quark_tokens.dart';
import 'calendar_search_result_row.dart';

/// One titled group in `CalendarSearchResults` (#4825) — "Coming up" or
/// "Earlier" — over a bordered card of its rows.
class CalendarSearchSection extends StatelessWidget {
  /// Creates a section with [heading] and [items].
  const CalendarSearchSection({
    required this.heading,
    required this.items,
    required this.compact,
    this.onEventTap,
    super.key,
  });

  /// The section title, such as "Coming up" or "Earlier".
  final String heading;

  /// The matching occurrences in display order.
  final List<CalendarEventItem> items;

  /// Whether the list is in its edge-to-edge phone layout.
  final bool compact;

  /// Called with the occurrence whose row was tapped.
  final ValueChanged<CalendarEventItem>? onEventTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            compact ? 16 : 4,
            compact ? 14 : 0,
            16,
            compact ? 6 : 8,
          ),
          child: Text(
            heading,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: tokens.secondaryForeground,
            ),
          ),
        ),
        Container(
          margin: EdgeInsets.only(bottom: compact ? 0 : 20),
          decoration: BoxDecoration(
            color: tokens.card,
            borderRadius: compact
                ? null
                : BorderRadius.circular(tokens.radiusLg),
            border: compact
                ? Border.symmetric(horizontal: BorderSide(color: tokens.border))
                : Border.all(color: tokens.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final (index, item) in items.indexed) ...[
                if (index > 0) Divider(height: 1, color: tokens.border),
                CalendarSearchResultRow(
                  item: item,
                  compact: compact,
                  onTap: onEventTap == null ? null : () => onEventTap!(item),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
