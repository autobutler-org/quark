import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/book_group_item.dart';
import '../theme/quark_tokens.dart';
import 'book_cover_pile.dart';

/// One book series as a card in a list: the first book's cover on a small
/// pile, so it reads as several books, the series' name, and how many of its
/// books there are, with an arrow that says the card opens.
///
/// The cover image comes from [coverBuilder], asked only when
/// [BookGroupItem.hasCover]; otherwise `QuarkBookCover`'s placeholder shows
/// the series' name. The whole card is one tap target, read by a screen
/// reader as the name and the count. Nothing animates, so reduced motion
/// needs nothing here.
///
/// Key prefix: `book_series_<id>` on the tappable card.
///
/// ```dart
/// QuarkBookSeriesCard(
///   series: BookGroupItem(id: 'little house', name: 'Little House', bookCount: 9),
///   coverBuilder: (context, s) => Image.network(coverUrl(s)),
///   onOpen: openSeries,
/// );
/// ```
class QuarkBookSeriesCard extends StatelessWidget {
  /// Shows [series], calling [onOpen] with it when tapped.
  const QuarkBookSeriesCard({
    required this.series,
    required this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// The width of the pile of covers beside the name.
  static const double coverWidth = 72;

  /// The series to show.
  final BookGroupItem series;

  /// Called with [series] when the card is tapped.
  final ValueChanged<BookGroupItem> onOpen;

  /// Builds the cover of the series' first book with one; asked only when
  /// [BookGroupItem.hasCover]. Null draws the placeholder.
  final Widget Function(BuildContext context, BookGroupItem series)?
  coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final series = this.series;
    final coverBuilder = this.coverBuilder;
    return Semantics(
      button: true,
      label: '${series.name}, ${series.countLabel}',
      excludeSemantics: true,
      onTap: () => onOpen(series),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('book_series_${series.id}'),
          onTap: () => onOpen(series),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingMd,
              vertical: tokens.spacingSm,
            ),
            child: Row(
              spacing: tokens.spacingMd,
              children: [
                SizedBox(
                  width: coverWidth,
                  child: BookCoverPile(
                    title: series.name,
                    coverBuilder: series.hasCover && coverBuilder != null
                        ? (context) => coverBuilder(context, series)
                        : null,
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        series.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: tokens.foreground,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        series.countLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: tokens.mutedForeground),
                      ),
                    ],
                  ),
                ),
                Icon(QuarkIcons.chevron_right, color: tokens.mutedForeground),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
