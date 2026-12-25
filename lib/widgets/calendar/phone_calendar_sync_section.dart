import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/calendar/phone_calendar_bulk_removal_card.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// Two-way phone calendar sync controls shown inside `CalendarSyncDialog` on
/// iPhone and Android (#4890, #5485).
///
/// Presentational: receives immutable state from `PhoneCalendarSyncController`
/// and reports actions via callbacks. Uses plain household words throughout and
/// never mentions calendar protocols or file formats.
///
/// Keys:
/// - `phone_calendar_sync_section`
/// - `phone_calendar_sync_toggle`
/// - `phone_calendar_sync_now`
/// - `phone_calendar_include_household`
/// - `phone_calendar_include_private`
/// - `phone_calendar_bulk_warning`, `phone_calendar_bulk_restore`,
///   `phone_calendar_bulk_delete` (when [pendingBulkRemovalCount] > 0)
class PhoneCalendarSyncSection extends StatelessWidget {
  /// Creates the phone calendar sync section.
  const PhoneCalendarSyncSection({
    required this.isEnabled,
    required this.isSyncing,
    required this.statusMessage,
    required this.includeHouseholdEvents,
    required this.includePrivateEvents,
    required this.isCloudContainer,
    required this.hasAttentionState,
    required this.pendingBulkRemovalCount,
    required this.skippedRepeatCount,
    required this.conflictCopiesCreated,
    required this.onToggleEnabled,
    required this.onSyncNow,
    required this.onToggleHouseholdEvents,
    required this.onTogglePrivateEvents,
    required this.onRestoreBulkToPhone,
    required this.onConfirmBulkDelete,
    super.key,
  });

  /// Whether two-way phone calendar sync is currently turned on.
  final bool isEnabled;

  /// Whether a sync or state change is in flight.
  final bool isSyncing;

  /// Plain-language status line (`"Synced just now"`, `"Off on this phone."`,
  /// etc.).
  final String statusMessage;

  /// Whether **Include everyone else's events** is on.
  final bool includeHouseholdEvents;

  /// Whether **Include my private events** is on.
  final bool includePrivateEvents;

  /// Whether this phone's `Quark` calendar syncs through iCloud or another
  /// cloud calendar account.
  final bool isCloudContainer;

  /// Whether [statusMessage] represents an error or blocked permission state.
  final bool hasAttentionState;

  /// Number of events held back by the bulk-wipe circuit breaker.
  final int pendingBulkRemovalCount;

  /// Number of phone events skipped because of an unsupported repeat schedule.
  final int skippedRepeatCount;

  /// Number of conflict copies created on the last conflicting sync pass.
  final int conflictCopiesCreated;

  /// Flips **Sync with this phone's calendar** on or off.
  final ValueChanged<bool> onToggleEnabled;

  /// Starts an immediate foreground sync pass.
  final VoidCallback onSyncNow;

  /// Flips **Include everyone else's events**.
  final ValueChanged<bool> onToggleHouseholdEvents;

  /// Flips **Include my private events**.
  final ValueChanged<bool> onTogglePrivateEvents;

  /// Restores paused bulk-removed events back onto this phone.
  final VoidCallback onRestoreBulkToPhone;

  /// Deletes paused bulk-removed events from Quark.
  final VoidCallback onConfirmBulkDelete;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final theme = Theme.of(context);
    final heading = theme.textTheme.titleSmall;
    final statusStyle = theme.textTheme.bodySmall?.copyWith(
      color: hasAttentionState ? tokens.error : tokens.mutedForeground,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final noteStyle = theme.textTheme.bodySmall?.copyWith(
      color: tokens.secondaryForeground,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return Column(
      key: const ValueKey('phone_calendar_sync_section'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Phone calendar', style: heading),
        SizedBox(height: tokens.spacingXs),
        SettingsRow.toggle(
          key: const ValueKey('phone_calendar_sync_toggle'),
          title: const Text("Sync with this phone's calendar"),
          subtitle: const Text(
            "Keep a calendar called Quark in this phone's Calendar app so "
            'events you add or change in either place stay in sync. Quark '
            'never reads your other calendars.',
          ),
          value: isEnabled,
          onChanged: isSyncing ? null : onToggleEnabled,
        ),
        Row(
          children: [
            if (isSyncing) ...[
              const QuarkLoader(size: 16),
              SizedBox(width: tokens.spacingXs),
            ],
            Expanded(
              child: Text(
                statusMessage,
                key: const ValueKey('phone_calendar_sync_status'),
                style: statusStyle,
              ),
            ),
            if (isEnabled) ...[
              SizedBox(width: tokens.spacingSm),
              OutlinedButton(
                key: const ValueKey('phone_calendar_sync_now'),
                onPressed: isSyncing ? null : onSyncNow,
                child: isSyncing
                    ? const QuarkLoader(size: 20)
                    : const Text('Sync now'),
              ),
            ],
          ],
        ),
        if (isEnabled && conflictCopiesCreated > 0) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            conflictCopiesCreated == 1
                ? '1 event was changed in both places, so both versions were '
                      'kept.'
                : '$conflictCopiesCreated events were changed in both places, '
                      'so both versions were kept.',
            key: const ValueKey('phone_calendar_conflict_note'),
            style: noteStyle,
          ),
        ],
        if (isEnabled && skippedRepeatCount > 0) ...[
          SizedBox(height: tokens.spacingXs),
          Text(
            skippedRepeatCount == 1
                ? "1 event on this phone repeats in a way Quark can't show yet."
                : '$skippedRepeatCount events on this phone repeat in a way '
                      "Quark can't show yet.",
            key: const ValueKey('phone_calendar_skipped_note'),
            style: noteStyle,
          ),
        ],
        if (isEnabled && pendingBulkRemovalCount > 0) ...[
          SizedBox(height: tokens.spacingSm),
          PhoneCalendarBulkRemovalCard(
            removedCount: pendingBulkRemovalCount,
            isBusy: isSyncing,
            onRestoreToPhone: onRestoreBulkToPhone,
            onDeleteFromQuark: onConfirmBulkDelete,
          ),
        ],
        if (isEnabled) ...[
          SizedBox(height: tokens.spacingXs),
          SettingsRow.toggle(
            key: const ValueKey('phone_calendar_include_household'),
            title: const Text("Include everyone else's events"),
            subtitle: const Text(
              "Show the whole household's events in this phone's Calendar app, "
              'not just yours.',
            ),
            value: includeHouseholdEvents,
            onChanged: isSyncing ? null : onToggleHouseholdEvents,
          ),
          SettingsRow.toggle(
            key: const ValueKey('phone_calendar_include_private'),
            title: const Text('Include my private events'),
            subtitle: Text(
              isCloudContainer
                  ? "Events marked 'Only I can see this' stay in Quark unless "
                        "you turn this on. This phone's calendar syncs through "
                        'iCloud.'
                  : "Events marked 'Only I can see this' stay in Quark unless "
                        'you turn this on.',
            ),
            value: includePrivateEvents,
            onChanged: isSyncing ? null : onTogglePrivateEvents,
          ),
        ],
      ],
    );
  }
}
