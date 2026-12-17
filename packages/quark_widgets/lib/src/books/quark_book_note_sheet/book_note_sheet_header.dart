import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../theme/quark_tokens.dart';

/// The top bar of `QuarkBookNoteSheet`: its heading and close button, colored
/// to match the reader's page.
class BookNoteSheetHeader extends StatelessWidget {
  /// Creates the header showing [title] and calling [onClose] on close.
  const BookNoteSheetHeader({
    required this.title,
    required this.textColor,
    required this.mutedColor,
    required this.onClose,
    super.key,
  });

  /// The heading, such as "Note".
  final String title;

  /// The heading's text color.
  final Color textColor;

  /// The close icon's color.
  final Color mutedColor;

  /// Called when the close button is tapped.
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = QuarkTokens.of(context);
    return Padding(
      padding: EdgeInsetsDirectional.fromSTEB(
        tokens.spacingMd,
        tokens.spacingXs,
        tokens.spacingXs,
        0,
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('book_note_close'),
            tooltip: 'Close',
            icon: const Icon(QuarkIcons.close),
            color: mutedColor,
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(
                Size.square(kMinInteractiveDimension),
              ),
            ),
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}
