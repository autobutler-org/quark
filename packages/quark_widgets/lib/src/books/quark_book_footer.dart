import 'package:material_ui/material_ui.dart';

import '../models/book_progress_display.dart';
import '../theme/quark_tokens.dart';

/// One quiet line at the foot of a book page (#4851), showing whichever
/// progress cue the reader prefers: page in the book, percent, time left in
/// the chapter, time left in the book, the local clock, or nothing.
///
/// Tapping the line calls [onTap] so the caller can step to the next
/// [BookProgressDisplay] choice, as on an e-reader. When [display] is
/// [BookProgressDisplay.none], no text is drawn while keeping the quiet strip
/// tappable so the reader can tap it back without re-paginating the page.
///
/// Colors and spacing come from `QuarkTokens.of(context)`, which the reader's
/// `QuarkReaderPalette` theme overrides automatically. Text stays on a single
/// line truncated with an ellipsis so it never overflows on a narrow phone.
///
/// Key prefixes: `book_footer` on the footer strip, `book_footer_text` on the
/// rendered label when text is visible.
///
/// ```dart
/// QuarkBookFooter(
///   display: BookProgressDisplay.page,
///   currentPage: 87,
///   totalPages: 412,
///   progress: 0.21,
///   chapterTimeLeft: const Duration(minutes: 6),
///   bookTimeLeft: const Duration(hours: 2, minutes: 14),
///   onTap: controller.cycleProgressDisplay,
/// );
/// ```
class QuarkBookFooter extends StatelessWidget {
  /// Creates a quiet reading progress footer for [display].
  const QuarkBookFooter({
    required this.display,
    this.currentPage,
    this.totalPages,
    this.progress,
    this.chapterTimeLeft,
    this.bookTimeLeft,
    this.now,
    this.onTap,
    super.key,
  });

  /// Minimum height so the tappable footer clears the 48dp touch guideline
  /// while growing naturally at large system text scales.
  static const double minHeight = 48;

  /// Which progress cue to display.
  final BookProgressDisplay display;

  /// One-based current page in the book, used for [BookProgressDisplay.page].
  final int? currentPage;

  /// Total pages in the book, used for [BookProgressDisplay.page].
  final int? totalPages;

  /// Progress through the book from 0 to 1, used for
  /// [BookProgressDisplay.percent].
  final double? progress;

  /// Estimated time remaining in the current chapter, used for
  /// [BookProgressDisplay.chapterTimeLeft].
  final Duration? chapterTimeLeft;

  /// Estimated time remaining in the book, used for
  /// [BookProgressDisplay.bookTimeLeft].
  final Duration? bookTimeLeft;

  /// Local time to display for [BookProgressDisplay.clock]; defaults to
  /// `DateTime.now()` when omitted.
  final DateTime? now;

  /// Called when the footer strip is tapped to cycle to the next choice; null
  /// leaves the footer non-interactive.
  final VoidCallback? onTap;

  /// Formats [remaining] as a concise reading-time label for [scope]
  /// (`'chapter'` or `'book'`), e.g. `"6 min left in chapter"` or
  /// `"2 hr 14 min left in book"`.
  static String formatTimeLeft(Duration remaining, String scope) {
    final totalMinutes = remaining.isNegative
        ? 0
        : (remaining.inSeconds / 60).round();
    if (totalMinutes < 1) return '< 1 min left in $scope';
    if (totalMinutes < 60) return '$totalMinutes min left in $scope';
    final hours = totalMinutes ~/ 60;
    final minutes = totalMinutes % 60;
    if (minutes == 0) return '$hours hr left in $scope';
    return '$hours hr $minutes min left in $scope';
  }

  String _label(BuildContext context) {
    switch (display) {
      case BookProgressDisplay.page:
        final current = currentPage;
        final total = totalPages;
        if (current == null || total == null || total <= 0) return '';
        return 'Page ${current.clamp(1, total)} of $total';
      case BookProgressDisplay.percent:
        final value = progress;
        if (value == null) return '';
        return '${(value.clamp(0.0, 1.0) * 100).round()}%';
      case BookProgressDisplay.chapterTimeLeft:
        final remaining = chapterTimeLeft;
        if (remaining == null) return '';
        return formatTimeLeft(remaining, 'chapter');
      case BookProgressDisplay.bookTimeLeft:
        final remaining = bookTimeLeft;
        if (remaining == null) return '';
        return formatTimeLeft(remaining, 'book');
      case BookProgressDisplay.clock:
        final time = now ?? DateTime.now();
        final localizations = MaterialLocalizations.of(context);
        return localizations.formatTimeOfDay(
          TimeOfDay.fromDateTime(time),
          alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
        );
      case BookProgressDisplay.none:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    final label = _label(context);
    final content = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: minHeight),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingMd,
          vertical: tokens.spacingSm,
        ),
        child: Align(
          alignment: Alignment.center,
          heightFactor: 1,
          child: label.isEmpty
              ? const SizedBox.shrink()
              : Text(
                  label,
                  key: const ValueKey('book_footer_text'),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: tokens.mutedForeground,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
        ),
      ),
    );

    final onTap = this.onTap;
    return Material(
      color: tokens.background,
      child: onTap == null
          ? SizedBox(
              key: const ValueKey('book_footer'),
              width: double.infinity,
              child: content,
            )
          : Semantics(
              button: true,
              label: label.isEmpty ? 'Progress hidden' : null,
              hint: 'Switch progress display',
              child: InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: const ValueKey('book_footer'),
                onTap: onTap,
                child: SizedBox(width: double.infinity, child: content),
              ),
            ),
    );
  }
}
