import 'package:material_ui/material_ui.dart';

import '../core/quark_menu_button.dart';
import '../models/followed_calendar_item.dart';
import '../models/quark_menu_entry.dart';
import '../theme/quark_tokens.dart';
import 'calendar_labels.dart';

/// One followed calendar in the Sync dialog (#4885): its color, its name,
/// when it was last updated, a switch that shows or hides its events, and a
/// menu with Rename, Change color and Stop following.
///
/// A calendar whose last read failed says since when, in the warning color:
/// "Couldn't be reached since Tuesday". Times are said from [now].
///
/// Key prefixes: `followed_calendar_<id>` on the row,
/// `followed_calendar_visible_<id>` on the switch,
/// `followed_calendar_menu_<id>` on the menu button, and
/// `followed_calendar_rename_<id>`, `followed_calendar_color_<id>` and
/// `followed_calendar_remove_<id>` on its rows.
///
/// ```dart
/// FollowedCalendarRow(
///   calendar: FollowedCalendarItem(id: 3, name: 'School terms'),
///   now: DateTime.now(),
///   onVisibleChanged: (visible) => setVisible(3, visible),
///   onRename: () => rename(3),
///   onChangeColor: () => recolor(3),
///   onStopFollowing: () => stopFollowing(3),
/// );
/// ```
class FollowedCalendarRow extends StatelessWidget {
  /// Creates the row for [calendar].
  const FollowedCalendarRow({
    required this.calendar,
    required this.now,
    required this.onVisibleChanged,
    required this.onRename,
    required this.onChangeColor,
    required this.onStopFollowing,
    super.key,
  });

  /// The calendar the row shows.
  final FollowedCalendarItem calendar;

  /// The time "Updated 2 hours ago" is measured from.
  final DateTime now;

  /// Called with whether its events should show.
  final ValueChanged<bool> onVisibleChanged;

  /// Called when Rename is picked.
  final VoidCallback onRename;

  /// Called when Change color is picked.
  final VoidCallback onChangeColor;

  /// Called when Stop following is picked. The caller confirms.
  final VoidCallback onStopFollowing;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final colors = tokens.eventColors;
    final id = calendar.id;
    final updated = calendar.lastUpdated;
    final status = calendar.failing
        ? CalendarLabels.unreachableSince(
            updated,
            now,
            use24Hour: MediaQuery.alwaysUse24HourFormatOf(context),
          )
        : updated == null
        ? 'Not updated yet'
        : CalendarLabels.updated(updated, now);
    final small = Theme.of(context).textTheme.bodySmall;
    return Padding(
      key: ValueKey('followed_calendar_$id'),
      padding: EdgeInsets.symmetric(vertical: tokens.spacingXs),
      child: Row(
        children: [
          ExcludeSemantics(
            child: Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                color: colors[calendar.colorIndex.clamp(0, colors.length - 1)],
                shape: BoxShape.circle,
              ),
            ),
          ),
          SizedBox(width: tokens.spacingSm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  calendar.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  status,
                  style: small?.copyWith(
                    color: calendar.failing
                        ? tokens.warning
                        : tokens.mutedForeground,
                  ),
                ),
              ],
            ),
          ),
          Tooltip(
            message: calendar.visible
                ? 'Hide ${calendar.name}'
                : 'Show ${calendar.name}',
            child: Switch(
              key: ValueKey('followed_calendar_visible_$id'),
              value: calendar.visible,
              onChanged: onVisibleChanged,
            ),
          ),
          QuarkMenuButton(
            key: ValueKey('followed_calendar_menu_$id'),
            tooltip: 'Actions for ${calendar.name}',
            entries: [
              QuarkMenuEntry(
                key: ValueKey('followed_calendar_rename_$id'),
                label: 'Rename',
                onSelected: onRename,
              ),
              QuarkMenuEntry(
                key: ValueKey('followed_calendar_color_$id'),
                label: 'Change color',
                onSelected: onChangeColor,
              ),
              QuarkMenuEntry(
                key: ValueKey('followed_calendar_remove_$id'),
                label: 'Stop following',
                destructive: true,
                onSelected: onStopFollowing,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
