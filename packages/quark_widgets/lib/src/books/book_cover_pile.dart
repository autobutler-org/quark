import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import 'quark_book_cover.dart';

/// One cover on a small pile of plain boards, so it reads as several books:
/// what a book collection's card and a series' card show.
///
/// [coverBuilder] is `QuarkBookCover`'s; null shows its placeholder with
/// [title] on it. Nothing animates.
class BookCoverPile extends StatelessWidget {
  /// Draws [title]'s cover on a pile.
  const BookCoverPile({required this.title, this.coverBuilder, super.key});

  /// How far each book under the cover peeks out, up and to the side.
  static const double offset = 6;

  /// The name on the placeholder cover.
  final String title;

  /// Builds the cover image; null draws the placeholder.
  final WidgetBuilder? coverBuilder;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final radius = BorderRadius.circular(tokens.radiusMd);
    Widget pileBook(double inset) => Positioned.fill(
      left: inset,
      right: offset * 2 - inset,
      top: offset * 2 - inset,
      bottom: inset,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: tokens.card,
          borderRadius: radius,
          border: Border.all(color: tokens.border),
        ),
      ),
    );
    return Stack(
      children: [
        pileBook(offset * 2),
        pileBook(offset),
        Padding(
          padding: const EdgeInsets.only(top: offset * 2, right: offset * 2),
          child: QuarkBookCover(title: title, coverBuilder: coverBuilder),
        ),
      ],
    );
  }
}
