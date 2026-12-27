import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../models/book_group_item.dart';
import '../theme/quark_tokens.dart';
import 'quark_book_cover.dart';

/// One author in a library as a list row: a small cover from one of their
/// books, their name, and how many of their books there are, with an arrow
/// that says the row opens.
///
/// The cover image comes from [coverBuilder], asked only when
/// [BookGroupItem.hasCover]; otherwise `QuarkBookCover`'s placeholder shows.
/// The whole row is one tap target, read by a screen reader as the name and
/// the count. Nothing animates, so reduced motion needs nothing here.
///
/// Key prefix: `book_author_<id>` on the tappable row.
///
/// ```dart
/// QuarkBookAuthorRow(
///   author: BookGroupItem(id: 'austen', name: 'Jane Austen', bookCount: 6),
///   coverBuilder: (context, a) => Image.network(coverUrl(a)),
///   onOpen: openAuthor,
/// );
/// ```
class QuarkBookAuthorRow extends StatelessWidget {
  /// Shows [author], calling [onOpen] with it when tapped.
  const QuarkBookAuthorRow({
    required this.author,
    required this.onOpen,
    this.coverBuilder,
    super.key,
  });

  /// The row's least height, a comfortable tap target.
  static const double minHeight = 72;

  /// The width of the cover beside the name.
  static const double coverWidth = 44;

  /// The author to show.
  final BookGroupItem author;

  /// Called with [author] when the row is tapped.
  final ValueChanged<BookGroupItem> onOpen;

  /// Builds the cover of one of the author's books; asked only when
  /// [BookGroupItem.hasCover]. Null draws the placeholder.
  final Widget Function(BuildContext context, BookGroupItem author)?
  coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final author = this.author;
    final coverBuilder = this.coverBuilder;
    return Semantics(
      button: true,
      label: '${author.name}, ${author.countLabel}',
      excludeSemantics: true,
      onTap: () => onOpen(author),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: WidgetStateMouseCursor.clickable,
          key: ValueKey('book_author_${author.id}'),
          onTap: () => onOpen(author),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: minHeight),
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
                    child: QuarkBookCover(
                      title: author.name,
                      coverBuilder: author.hasCover && coverBuilder != null
                          ? (context) => coverBuilder(context, author)
                          : null,
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          author.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: tokens.foreground,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          author.countLabel,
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
      ),
    );
  }
}
