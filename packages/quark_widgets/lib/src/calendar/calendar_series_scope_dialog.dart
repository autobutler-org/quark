import 'package:material_ui/material_ui.dart';

import '../models/calendar_series_action.dart';
import '../models/calendar_series_scope.dart';
import '../theme/quark_tokens.dart';

/// Asks which occurrences a move, edit, or delete applies to on a repeating
/// event (#3215, #4818).
///
/// Offers up to three choices and Cancel in one order: "This event" (omitted
/// when [onThisEvent] is null, such as when the repeat rule itself changed),
/// "This and following", "All events", and "Cancel". [action] picks the title,
/// verb, button style (error color for delete), and key prefix. [initialFocus]
/// chooses which button starts focused for keyboard use, falling back to
/// "This and following" when "This event" is omitted.
///
/// It does not close itself: the callbacks fire, and the caller that pushed
/// the dialog pops it. The copy and the buttons scroll when the window is
/// too short for them, so the choices stay reachable on a phone and at large
/// text.
///
/// Key prefixes: `calendar_<action>_this`, `calendar_<action>_following`,
/// `calendar_<action>_all`, and `calendar_<action>_cancel`, where `<action>`
/// is `move`, `edit`, or `delete` (for example `calendar_move_following`,
/// `calendar_edit_this`, `calendar_delete_all`).
///
/// ```dart
/// showDialog<void>(
///   context: context,
///   builder: (ctx) => CalendarSeriesScopeDialog(
///     title: 'Soccer practice',
///     action: CalendarSeriesAction.edit,
///     initialFocus: CalendarSeriesScope.one,
///     onThisEvent: () => Navigator.of(ctx).pop(),
///     onThisAndFollowing: () => Navigator.of(ctx).pop(),
///     onAllEvents: () => Navigator.of(ctx).pop(),
///     onCancel: () => Navigator.of(ctx).pop(),
///   ),
/// );
/// ```
class CalendarSeriesScopeDialog extends StatelessWidget {
  /// Creates the scope question for [action] on the event titled [title].
  const CalendarSeriesScopeDialog({
    required this.title,
    required this.action,
    required this.onThisAndFollowing,
    required this.onAllEvents,
    required this.onCancel,
    this.onThisEvent,
    this.initialFocus = CalendarSeriesScope.following,
    super.key,
  });

  /// The repeating event's title.
  final String title;

  /// Whether the user is moving, editing, or deleting the event.
  final CalendarSeriesAction action;

  /// Called when "This event" is tapped. Null hides the "This event" choice
  /// (for example, when the repeat rule itself changed).
  final VoidCallback? onThisEvent;

  /// Called when "This and following" is tapped.
  final VoidCallback onThisAndFollowing;

  /// Called when "All events" is tapped.
  final VoidCallback onAllEvents;

  /// Called when "Cancel" is tapped.
  final VoidCallback onCancel;

  /// Which choice starts focused for keyboard navigation. Defaults to
  /// [CalendarSeriesScope.following], and falls back to it if
  /// [CalendarSeriesScope.one] is requested while [onThisEvent] is null.
  final CalendarSeriesScope initialFocus;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final trimmed = title.trim();
    final prefix = 'calendar_${action.name}';
    final (heading, body) = switch (action) {
      CalendarSeriesAction.move => (
        trimmed.isEmpty ? 'Move this repeating event?' : 'Move $trimmed?',
        'This event repeats. Choose which ones move.',
      ),
      CalendarSeriesAction.edit => (
        trimmed.isEmpty ? 'Edit this repeating event?' : 'Edit $trimmed?',
        'This event repeats. Choose which ones change.',
      ),
      CalendarSeriesAction.delete => (
        trimmed.isEmpty ? 'Delete this repeating event?' : 'Delete $trimmed?',
        'This event repeats. Choose which ones to delete.',
      ),
    };
    final focus = initialFocus == CalendarSeriesScope.one && onThisEvent == null
        ? CalendarSeriesScope.following
        : initialFocus;
    final buttonStyle = action == CalendarSeriesAction.delete
        ? FilledButton.styleFrom(
            backgroundColor: tokens.error,
            foregroundColor: tokens.errorForeground,
          )
        : null;

    return AlertDialog(
      scrollable: true,
      title: Text(heading),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(body),
          SizedBox(height: tokens.spacingMd),
          if (onThisEvent != null) ...[
            FilledButton(
              key: ValueKey('${prefix}_this'),
              autofocus: focus == CalendarSeriesScope.one,
              style: buttonStyle,
              onPressed: onThisEvent,
              child: const Text('This event'),
            ),
            SizedBox(height: tokens.spacingSm),
          ],
          FilledButton(
            key: ValueKey('${prefix}_following'),
            autofocus: focus == CalendarSeriesScope.following,
            style: buttonStyle,
            onPressed: onThisAndFollowing,
            child: const Text('This and following'),
          ),
          SizedBox(height: tokens.spacingSm),
          FilledButton(
            key: ValueKey('${prefix}_all'),
            autofocus: focus == CalendarSeriesScope.all,
            style: buttonStyle,
            onPressed: onAllEvents,
            child: const Text('All events'),
          ),
          SizedBox(height: tokens.spacingSm),
          TextButton(
            key: ValueKey('${prefix}_cancel'),
            onPressed: onCancel,
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }
}
