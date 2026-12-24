import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../core/empty_state_widget.dart';
import '../core/quark_loader.dart';
import '../models/calendar_event_item.dart';
import '../models/calendar_holiday_search_item.dart';
import '../theme/quark_tokens.dart';
import 'calendar_search_results/calendar_search_holiday_section.dart';
import 'calendar_search_results/calendar_search_section.dart';

/// Calendar search results grouped into "Coming up" (soonest first) and
/// "Earlier" (most recent first) (#4825).
///
/// Each row shows the event's title, date in words, time and place. Loading,
/// error and empty states are explicit inputs: [isLoading] shows a
/// `QuarkLoader`, [error] shows the caller's sentence with an optional
/// **Try again** button, an empty search after [hasSearched] reads
/// "No events match", and before a search has run it prompts the user to type.
///
/// Key prefixes: `calendar_search_result_<item.key>` on each row, and
/// `calendar_search_retry` on the error retry button.
///
/// ```dart
/// CalendarSearchResults(
///   comingUp: controller.comingUp,
///   earlier: controller.earlier,
///   hasSearched: controller.hasSearched,
///   isLoading: controller.isLoading,
///   error: errorText,
///   onEventTap: (item) => openDay(item.start),
///   onRetry: controller.retry,
/// );
/// ```
class CalendarSearchResults extends StatelessWidget {
  /// Creates the grouped search results view.
  const CalendarSearchResults({
    required this.comingUp,
    required this.earlier,
    this.holidays = const [],
    this.hasSearched = false,
    this.isLoading = false,
    this.error,
    this.onEventTap,
    this.onHolidayTap,
    this.onRetry,
    super.key,
  });

  /// Matching occurrences at or after now, ordered soonest first.
  final List<CalendarEventItem> comingUp;

  /// Matching occurrences before now, ordered most recent first.
  final List<CalendarEventItem> earlier;

  /// Matching public holidays, shown in a quiet **Holidays** section below
  /// **Coming up** and above **Earlier** (#4887).
  final List<CalendarHolidaySearchItem> holidays;

  /// Whether a search has completed for the current query.
  final bool hasSearched;

  /// Whether a search request is currently running.
  final bool isLoading;

  /// A user-facing error sentence from the caller, or null.
  final String? error;

  /// Called with the occurrence whose row was tapped.
  final ValueChanged<CalendarEventItem>? onEventTap;

  /// Called with the holiday whose row was tapped.
  final ValueChanged<CalendarHolidaySearchItem>? onHolidayTap;

  /// Called by the "Try again" button under [error]. Null hides the button.
  final VoidCallback? onRetry;

  /// Below this width the list runs edge to edge in the phone layout.
  static const double compactWidth = 600;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    if (isLoading) {
      return const Center(child: QuarkLoader());
    }
    if (error != null) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: tokens.error),
              ),
              if (onRetry != null) ...[
                SizedBox(height: tokens.spacingSm),
                FilledButton(
                  key: const ValueKey('calendar_search_retry'),
                  onPressed: onRetry,
                  child: const Text('Try again'),
                ),
              ],
            ],
          ),
        ),
      );
    }
    if (comingUp.isEmpty && earlier.isEmpty && holidays.isEmpty) {
      if (!hasSearched) {
        return const EmptyStateWidget(
          icon: QuarkIcons.search,
          headline: 'Search the calendar',
          subtext:
              'Type at least 2 characters to search titles, places and notes.',
        );
      }
      return const EmptyStateWidget(
        icon: QuarkIcons.search,
        headline: 'No events match',
        subtext: 'Try a different word from the title, place or notes.',
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < compactWidth;
        return ListView(
          padding: EdgeInsets.symmetric(
            horizontal: compact
                ? 0
                : ((constraints.maxWidth - 760) / 2).clamp(
                    tokens.spacingMd,
                    double.infinity,
                  ),
            vertical: compact ? 0 : tokens.spacingLg,
          ),
          children: [
            if (comingUp.isNotEmpty)
              CalendarSearchSection(
                heading: 'Coming up',
                items: comingUp,
                compact: compact,
                onEventTap: onEventTap,
              ),
            if (holidays.isNotEmpty)
              CalendarSearchHolidaySection(
                items: holidays,
                compact: compact,
                onHolidayTap: onHolidayTap,
              ),
            if (earlier.isNotEmpty)
              CalendarSearchSection(
                heading: 'Earlier',
                items: earlier,
                compact: compact,
                onEventTap: onEventTap,
              ),
          ],
        );
      },
    );
  }
}
