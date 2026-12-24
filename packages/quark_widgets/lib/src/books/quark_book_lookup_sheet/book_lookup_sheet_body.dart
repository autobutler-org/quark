import 'package:material_ui/material_ui.dart';

import '../../core/quark_loader.dart';
import '../../models/book_lookup_item.dart';
import '../../theme/quark_tokens.dart';
import 'book_lookup_sheet_entry.dart';

/// Scrollable content region of `QuarkBookLookupSheet`: loading spinner,
/// error state, missing-dictionary notice, not-found notice, or structured
/// dictionary senses with attribution.
class BookLookupSheetBody extends StatelessWidget {
  /// Creates the lookup sheet body.
  const BookLookupSheetBody({
    required this.query,
    required this.languageName,
    required this.entries,
    required this.expanded,
    required this.isLoading,
    required this.packMissing,
    required this.missingPackInstructions,
    required this.notFound,
    required this.bodyStyle,
    required this.mutedStyle,
    required this.posStyle,
    required this.accentColor,
    this.error,
    this.attribution,
    this.onRetry,
    super.key,
  });

  /// How many senses are shown in the collapsed compact view.
  static const int compactSenseLimit = 3;

  /// The word or phrase the reader looked up.
  final String query;

  /// Human-readable dictionary language name (for example `English`).
  final String languageName;

  /// Grouped part-of-speech entries to display when found.
  final List<BookLookupEntryItem> entries;

  /// Whether full senses, examples, synonyms, and attribution are expanded.
  final bool expanded;

  /// Whether a lookup request is currently in flight.
  final bool isLoading;

  /// Whether no dictionary pack is installed for [languageName].
  final bool packMissing;

  /// Plain-language instructions explaining how to install a dictionary pack.
  final String missingPackInstructions;

  /// Whether a pack is installed but contains no entry for [query].
  final bool notFound;

  /// User-facing error sentence composed by the app's `Errors` helper.
  final String? error;

  /// Source and license attribution shown when [expanded] is true.
  final BookLookupAttributionItem? attribution;

  /// Text style for body copy and sense glosses.
  final TextStyle bodyStyle;

  /// Text style for secondary copy, examples, and attribution.
  final TextStyle mutedStyle;

  /// Text style for part-of-speech headings.
  final TextStyle posStyle;

  /// Accent color for action buttons inside the body.
  final Color accentColor;

  /// Called when the reader taps **Try again** in the error state.
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);

    if (isLoading) {
      return Padding(
        padding: EdgeInsets.all(tokens.spacingLg),
        child: const Center(child: QuarkLoader(size: 20)),
      );
    }

    if (error case final message?) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          tokens.spacingMd,
          tokens.spacingXs,
          tokens.spacingMd,
          tokens.spacingMd,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spacingSm,
          children: [
            Text(message, style: bodyStyle),
            if (onRetry != null)
              OutlinedButton(
                key: const ValueKey('book_lookup_retry'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: accentColor,
                  minimumSize: const Size(
                    kMinInteractiveDimension,
                    kMinInteractiveDimension,
                  ),
                ),
                onPressed: onRetry,
                child: const Text('Try again'),
              ),
          ],
        ),
      );
    }

    if (packMissing) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          tokens.spacingMd,
          tokens.spacingXs,
          tokens.spacingMd,
          tokens.spacingSm,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: tokens.spacingXs,
          children: [
            Text(
              'No $languageName dictionary installed yet.',
              style: bodyStyle.copyWith(fontWeight: FontWeight.w600),
            ),
            if (missingPackInstructions.trim().isNotEmpty)
              Text(missingPackInstructions, style: mutedStyle),
          ],
        ),
      );
    }

    if (notFound || entries.isEmpty) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          tokens.spacingMd,
          tokens.spacingXs,
          tokens.spacingMd,
          tokens.spacingMd,
        ),
        child: Text(
          'No entry for "$query" in $languageName.',
          style: bodyStyle,
        ),
      );
    }

    var remaining = expanded ? 1 << 20 : compactSenseLimit;
    final visibleBlocks = <Widget>[];
    for (var i = 0; i < entries.length && remaining > 0; i++) {
      final entry = entries[i];
      if (entry.senses.isEmpty) continue;
      final take = entry.senses.length < remaining
          ? entry.senses.length
          : remaining;
      remaining -= take;
      visibleBlocks.add(
        BookLookupSheetEntry(
          posIndex: i,
          entry: entry,
          maxSenses: take,
          expanded: expanded,
          bodyStyle: bodyStyle,
          mutedStyle: mutedStyle,
          posStyle: posStyle,
        ),
      );
    }

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        tokens.spacingMd,
        tokens.spacingXs,
        tokens.spacingMd,
        tokens.spacingMd,
      ),
      child: SelectionArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: tokens.spacingSm,
          children: [
            ...visibleBlocks,
            if (expanded && attribution != null)
              Padding(
                padding: EdgeInsets.only(top: tokens.spacingXs),
                child: Text(attribution!.summary, style: mutedStyle),
              ),
          ],
        ),
      ),
    );
  }
}
