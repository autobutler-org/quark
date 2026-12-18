import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/books/reading_insights_current_book_card.dart';
import 'package:quark/widgets/slides/slides_error_view.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Books page's Insights tab (#4918): shows the reader's week of reading
/// bars, current and longest streaks, books finished this year, time spent in
/// the current book, and a plain privacy note stating that only the reader can
/// see their reading history.
///
/// Every state scrolls so a phone, whose bar has no refresh button, can pull
/// down to refresh (#4150).
///
/// Key prefixes: `books_insights_privacy_note` on the privacy note,
/// `books_insights_history_off` on the paused-history notice, plus the keys of
/// [QuarkReadingWeekBars], [QuarkReadingStreakTile], [QuarkFinishedBooksRow],
/// and [ReadingInsightsCurrentBookCard].
class BooksInsightsBody extends StatelessWidget {
  /// Shows the insights view or its loading, error, or empty state.
  const BooksInsightsBody({
    required this.loading,
    required this.error,
    required this.hasReading,
    required this.keepHistory,
    required this.weekDays,
    required this.weekTotalLabel,
    required this.currentStreakDays,
    required this.longestStreakDays,
    required this.finishedBooks,
    required this.onRetry,
    this.currentBook,
    this.currentBookSeconds = 0,
    this.estimatedTimeLeft,
    this.onOpenBook,
    this.coverBuilder,
    super.key,
  });

  /// Plain privacy notice shown on the page.
  static const privacyCopy = 'Only you can see your reading history.';

  /// Headline shown when the reader has not recorded any reading yet.
  static const emptyHeadline = 'Your reading will show up here.';

  /// Maximum content width on wide screens so cards stay readable.
  static const double maxContentWidth = 760;

  /// Whether the first insights fetch is still on its way.
  final bool loading;

  /// The thrown object from the last failed refresh; null when healthy.
  final Object? error;

  /// Whether there is any reading activity to display.
  final bool hasReading;

  /// Whether `"Keep my reading history"` is turned on.
  final bool keepHistory;

  /// The last 7 days of reading bars.
  final List<ReadingDayItem> weekDays;

  /// Formatted total reading time across [weekDays].
  final String weekTotalLabel;

  /// Consecutive reading days ending today or yesterday.
  final int currentStreakDays;

  /// Longest consecutive reading streak across all recorded history.
  final int longestStreakDays;

  /// Books finished this calendar year.
  final List<BookItem> finishedBooks;

  /// Called by the error view's retry button.
  final VoidCallback onRetry;

  /// Most recently read unfinished book, or null when none is in progress.
  final BookItem? currentBook;

  /// Active reading seconds recorded in [currentBook].
  final int currentBookSeconds;

  /// Optional pace-based time remaining label for [currentBook].
  final String? estimatedTimeLeft;

  /// Called when the reader taps a book cover to open it.
  final ValueChanged<BookItem>? onOpenBook;

  /// Builds a book's cover image; null draws placeholders.
  final Widget Function(BuildContext context, BookItem book)? coverBuilder;

  @override
  Widget build(BuildContext context) {
    if (loading) return const Center(child: QuarkLoader());
    final err = error;
    if (err != null) {
      return SlidesErrorView(
        error: err,
        action: 'load your reading insights',
        onRetry: onRetry,
      );
    }

    final tokens = QuarkTokens.of(context);
    if (!hasReading) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverFillRemaining(
            hasScrollBody: false,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                EmptyStateWidget(
                  icon: QuarkIcons.menu_book_outlined,
                  headline: emptyHeadline,
                  subtext: keepHistory
                      ? 'Open a book to start tracking your reading.'
                      : 'Reading history is off. Turn it on in Settings to '
                            'record new reading time.',
                ),
                SizedBox(height: tokens.spacingSm),
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: maxContentWidth,
                    ),
                    child: const QuarkInfoNote(
                      key: ValueKey('books_insights_privacy_note'),
                      text: privacyCopy,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      );
    }

    final activeBook = currentBook;
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.all(tokens.spacingMd),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: maxContentWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: tokens.spacingMd,
              children: [
                if (!keepHistory)
                  const QuarkInfoNote(
                    key: ValueKey('books_insights_history_off'),
                    text:
                        'Reading history is off. New reading time is not '
                        'being recorded.',
                  ),
                QuarkReadingWeekBars(
                  days: weekDays,
                  totalLabel: weekTotalLabel,
                ),
                QuarkReadingStreakTile(
                  currentDays: currentStreakDays,
                  longestDays: longestStreakDays,
                ),
                if (activeBook != null)
                  ReadingInsightsCurrentBookCard(
                    book: activeBook,
                    secondsSpent: currentBookSeconds,
                    estimatedTimeLeft: estimatedTimeLeft,
                    coverBuilder: coverBuilder,
                    onOpen: onOpenBook,
                  ),
                QuarkFinishedBooksRow(
                  books: finishedBooks,
                  coverBuilder: coverBuilder,
                  onOpen: onOpenBook,
                ),
                const QuarkInfoNote(
                  key: ValueKey('books_insights_privacy_note'),
                  text: privacyCopy,
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
