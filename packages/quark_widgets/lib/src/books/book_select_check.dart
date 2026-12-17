import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../theme/quark_tokens.dart';

/// The round check a book wears while books are being selected: filled with
/// a tick when [selected], an empty ring otherwise.
///
/// Drawn by `BookGridTile` over a cover's corner and by `QuarkBookListRow` at
/// the row's start. It is a picture, not a button: the whole tile or row is
/// the tap target, and says whether it is selected to a screen reader. It
/// does not animate, so it needs nothing for reduced motion.
///
/// Key prefix: `book_check_<id>`, set by the caller.
class BookSelectCheck extends StatelessWidget {
  /// Draws the check, ticked when [selected].
  const BookSelectCheck({required this.selected, super.key});

  /// The check's width and height.
  static const double size = 28;

  /// Whether the book is selected.
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    return ExcludeSemantics(
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: selected ? tokens.primary : tokens.card,
          border: Border.all(
            color: selected ? tokens.primary : tokens.outline,
            width: 2,
          ),
        ),
        child: selected
            ? Icon(QuarkIcons.check, size: 18, color: tokens.primaryForeground)
            : null,
      ),
    );
  }
}
