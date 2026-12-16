import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../models/followed_calendar_item.dart';
import '../theme/quark_tokens.dart';
import 'followed_calendar_row.dart';

/// The calendars the household follows, in the Sync dialog (#4885): one
/// [FollowedCalendarRow] each, a loader while [isLoading] with nothing yet,
/// [error] when the list could not load, and a line saying there are none.
///
/// Every callback names the calendar by id.
///
/// Key prefixes: `followed_calendars_loading`, `followed_calendars_error`
/// and `followed_calendars_empty`, and its rows' `followed_calendar_` keys.
///
/// ```dart
/// FollowedCalendarList(
///   calendars: calendars,
///   now: DateTime.now(),
///   onVisibleChanged: setVisible,
///   onRename: rename,
///   onChangeColor: recolor,
///   onStopFollowing: stopFollowing,
/// );
/// ```
class FollowedCalendarList extends StatelessWidget {
  /// Creates the list of [calendars].
  const FollowedCalendarList({
    required this.calendars,
    required this.now,
    required this.onVisibleChanged,
    required this.onRename,
    required this.onChangeColor,
    required this.onStopFollowing,
    this.isLoading = false,
    this.error,
    super.key,
  });

  /// The followed calendars, in the order to show them.
  final List<FollowedCalendarItem> calendars;

  /// The time each row's "Updated" is measured from.
  final DateTime now;

  /// Whether the list is loading. The loader shows only while [calendars]
  /// is empty, so a reload keeps the rows on screen.
  final bool isLoading;

  /// Why the list could not load, worded by the caller, or null.
  final String? error;

  /// Called with a calendar's id and whether its events should show.
  final void Function(int id, bool visible) onVisibleChanged;

  /// Called with the id of the calendar to rename.
  final ValueChanged<int> onRename;

  /// Called with the id of the calendar to recolor.
  final ValueChanged<int> onChangeColor;

  /// Called with the id of the calendar to stop following.
  final ValueChanged<int> onStopFollowing;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final error = this.error;
    if (calendars.isEmpty) {
      if (isLoading) {
        return const Align(
          key: ValueKey('followed_calendars_loading'),
          child: QuarkLoader(size: 20),
        );
      }
      return Text(
        error ?? "You don't follow any calendars yet.",
        key: ValueKey(
          error == null
              ? 'followed_calendars_empty'
              : 'followed_calendars_error',
        ),
        style: TextStyle(
          color: error == null ? tokens.mutedForeground : tokens.error,
        ),
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (error != null)
          Text(
            error,
            key: const ValueKey('followed_calendars_error'),
            style: TextStyle(color: tokens.error),
          ),
        for (final calendar in calendars)
          FollowedCalendarRow(
            calendar: calendar,
            now: now,
            onVisibleChanged: (visible) =>
                onVisibleChanged(calendar.id, visible),
            onRename: () => onRename(calendar.id),
            onChangeColor: () => onChangeColor(calendar.id),
            onStopFollowing: () => onStopFollowing(calendar.id),
          ),
      ],
    );
  }
}
