import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// Bottom action bar of `QuarkBookLookupSheet`: **More** / **Less** expansion,
/// **Search in book**, and explicit **Search the web** handoff.
class BookLookupSheetFooter extends StatelessWidget {
  /// Creates the lookup sheet footer.
  const BookLookupSheetFooter({
    required this.borderColor,
    required this.accentColor,
    required this.mutedColor,
    required this.expanded,
    required this.canExpand,
    required this.totalSenses,
    this.onOpenSettings,
    this.onToggleExpanded,
    this.onSearchInBook,
    this.onSearchWeb,
    super.key,
  });

  /// Top divider color matching the reader palette.
  final Color borderColor;

  /// Primary action color for **More** / **Less**.
  final Color accentColor;

  /// Secondary action color for search handoffs.
  final Color mutedColor;

  /// Whether the sheet is currently expanded.
  final bool expanded;

  /// Whether additional senses, examples, synonyms, or attribution exist.
  final bool canExpand;

  /// Total number of senses across all parts of speech.
  final int totalSenses;

  /// Called when an admin taps **Open Settings** in the missing-pack state.
  final VoidCallback? onOpenSettings;

  /// Called when **More** or **Less** is tapped.
  final VoidCallback? onToggleExpanded;

  /// Called when **Search in book** is tapped; null omits the button.
  final VoidCallback? onSearchInBook;

  /// Called when **Search the web** is tapped; null omits the button.
  final VoidCallback? onSearchWeb;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final showMore = canExpand && onToggleExpanded != null;
    if (onOpenSettings == null &&
        !showMore &&
        onSearchInBook == null &&
        onSearchWeb == null) {
      return const SizedBox.shrink();
    }

    final moreLabel = expanded
        ? 'Less'
        : totalSenses > 3
        ? 'More ($totalSenses senses)'
        : 'More';

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: borderColor)),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: tokens.spacingSm,
          vertical: tokens.spacingXs,
        ),
        child: Wrap(
          spacing: tokens.spacingXs,
          runSpacing: tokens.spacingXs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (onOpenSettings != null)
              TextButton(
                key: const ValueKey('book_lookup_open_settings'),
                style: TextButton.styleFrom(
                  foregroundColor: accentColor,
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                ),
                onPressed: onOpenSettings,
                child: const Text('Open Settings'),
              ),
            if (showMore)
              TextButton(
                key: const ValueKey('book_lookup_more'),
                style: TextButton.styleFrom(
                  foregroundColor: accentColor,
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                ),
                onPressed: onToggleExpanded,
                child: Text(moreLabel),
              ),
            if (onSearchInBook != null)
              TextButton(
                key: const ValueKey('book_lookup_search_book'),
                style: TextButton.styleFrom(
                  foregroundColor: mutedColor,
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                ),
                onPressed: onSearchInBook,
                child: const Text('Search in book'),
              ),
            if (onSearchWeb != null)
              TextButton(
                key: const ValueKey('book_lookup_search_web'),
                style: TextButton.styleFrom(
                  foregroundColor: mutedColor,
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                ),
                onPressed: onSearchWeb,
                child: const Text('Search the web'),
              ),
          ],
        ),
      ),
    );
  }
}
