import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';
import '../quark_book_cover.dart';

/// The cover in `QuarkBookEditDialog`: how it will look, **Change cover**, and
/// **Use the book's own cover** when one was chosen.
///
/// Key prefixes: `book_edit_cover`, `book_edit_change_cover`,
/// `book_edit_use_own_cover` and `book_edit_own_cover_note`.
class BookEditCover extends StatelessWidget {
  /// The cover of the book called [title].
  const BookEditCover({
    required this.title,
    required this.author,
    required this.coverBuilder,
    required this.returnsToOwn,
    required this.onChange,
    required this.onUseOwn,
    super.key,
  });

  /// How wide the cover is drawn.
  static const double coverWidth = 96;

  /// The title on the drawn cover.
  final String title;

  /// The authors on the drawn cover.
  final String author;

  /// Builds the picture; null draws the placeholder.
  final WidgetBuilder? coverBuilder;

  /// Whether saving goes back to the book's own cover.
  final bool returnsToOwn;

  /// Called by **Change cover**; null while the form is held still.
  final VoidCallback? onChange;

  /// Called by **Use the book's own cover**; null leaves it out.
  final VoidCallback? onUseOwn;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final useOwn = onUseOwn;
    return Row(
      spacing: tokens.spacingMd,
      children: [
        SizedBox(
          width: coverWidth,
          child: QuarkBookCover(
            key: const ValueKey('book_edit_cover'),
            title: title,
            author: author,
            coverBuilder: coverBuilder,
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingXs,
            children: [
              OutlinedButton.icon(
                key: const ValueKey('book_edit_change_cover'),
                onPressed: onChange,
                icon: const Icon(QuarkIcons.image_outlined),
                label: const Text('Change cover'),
              ),
              if (useOwn != null)
                TextButton(
                  key: const ValueKey('book_edit_use_own_cover'),
                  onPressed: useOwn,
                  child: const Text("Use the book's own cover"),
                ),
              if (returnsToOwn)
                Text(
                  "The book's own cover comes back when you save.",
                  key: const ValueKey('book_edit_own_cover_note'),
                  style: TextStyle(color: tokens.secondaryForeground),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
