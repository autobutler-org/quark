import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// A book's description in `QuarkBookDetails`, as plain text. A [foldable]
/// one shows [previewLines] lines with **More** until [expanded], and then
/// all of it with **Less**.
///
/// Key prefixes: `book_details_description` on the text and
/// `book_details_more` on More or Less.
class BookDetailsDescription extends StatelessWidget {
  /// Shows [description].
  const BookDetailsDescription({
    required this.description,
    required this.foldable,
    required this.expanded,
    required this.previewLines,
    this.onToggle,
    super.key,
  });

  /// The description, plain text.
  final String description;

  /// Whether it is long enough to fold.
  final bool foldable;

  /// Whether a foldable one shows whole.
  final bool expanded;

  /// How many lines a folded one shows.
  final int previewLines;

  /// Called by **More** and **Less**; null leaves the button out.
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final folded = foldable && !expanded;
    final onToggle = this.onToggle;
    return Padding(
      padding: EdgeInsets.only(top: tokens.spacingMd),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            description,
            key: const ValueKey('book_details_description'),
            maxLines: folded ? previewLines : null,
            overflow: folded ? TextOverflow.ellipsis : null,
            style: TextStyle(color: tokens.foreground, height: 1.4),
          ),
          if (foldable && onToggle != null)
            TextButton.icon(
              key: const ValueKey('book_details_more'),
              onPressed: onToggle,
              icon: Icon(
                expanded ? QuarkIcons.expand_less : QuarkIcons.expand_more,
              ),
              label: Text(expanded ? 'Less' : 'More'),
            ),
        ],
      ),
    );
  }
}
