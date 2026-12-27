import 'package:material_ui/material_ui.dart';

import '../layout/quark_app_bar.dart';
import '../models/book_lookup_item.dart';
import '../models/book_reader_style.dart';
import '../theme/quark_tokens.dart';
import 'quark_reader_panel.dart';
import 'quark_book_lookup_sheet/book_lookup_sheet_body.dart';
import 'quark_book_lookup_sheet/book_lookup_sheet_footer.dart';
import 'quark_book_lookup_sheet/book_lookup_sheet_header.dart';

/// A compact bottom sheet over a book's page showing a local dictionary
/// definition in the reader's own font and colors (#4879).
///
/// Modeled on `QuarkBookNoteSheet`, the sheet stays anchored at the bottom of
/// the page without shifting or re-paginating the book behind it. In compact
/// mode it caps its height at [defaultMaxHeightFactor] (showing the first 2–3
/// senses); tapping **More** expands it up to [expandedMaxHeightFactor] to
/// reveal remaining senses, example sentences, synonyms, and license
/// attribution. Nothing animates, so it honors reduced motion out of the box.
///
/// Key prefixes: `book_lookup_sheet` on the sheet card, `book_lookup_close` on
/// the close button, `book_lookup_lang_<code>` on each installed language chip,
/// `book_lookup_sense_<pos>_<index>` on each sense row, `book_lookup_more` on
/// **More** / **Less**, `book_lookup_search_book` on **Search in book**,
/// `book_lookup_search_web` on **Search the web**, `book_lookup_open_settings`
/// on **Open Settings**, and `book_lookup_retry` on **Try again**.
///
/// ```dart
/// QuarkBookLookupSheet(
///   query: 'running',
///   word: 'run',
///   matchedFrom: 'running',
///   ipa: '/ɹʌn/',
///   languageName: 'English',
///   entries: const [
///     BookLookupEntryItem(
///       pos: 'verb',
///       senses: [
///         BookLookupSenseItem(gloss: 'To move swiftly on foot.'),
///       ],
///     ),
///   ],
///   onClose: controller.close,
/// );
/// ```
class QuarkBookLookupSheet extends StatelessWidget {
  /// Creates a dictionary lookup sheet in [style].
  const QuarkBookLookupSheet({
    required this.query,
    required this.onClose,
    this.word = '',
    this.matchedFrom,
    this.ipa,
    this.entries = const [],
    this.attribution,
    this.languages = const [],
    this.activeLanguageCode,
    this.languageName = 'English',
    this.isLoading = false,
    this.packMissing = false,
    this.missingPackInstructions = '',
    this.notFound = false,
    this.error,
    this.expanded = false,
    this.style = BookReaderStyle.standard,
    this.maxHeightFactor = defaultMaxHeightFactor,
    this.expandedMaxHeightFactor = defaultExpandedMaxHeightFactor,
    this.onToggleExpanded,
    this.onSelectLanguage,
    this.onSearchInBook,
    this.onSearchWeb,
    this.onOpenSettings,
    this.onRetry,
    super.key,
  }) : assert(
         maxHeightFactor > 0 && maxHeightFactor < 1,
         'maxHeightFactor must keep part of the page visible',
       ),
       assert(
         expandedMaxHeightFactor >= maxHeightFactor &&
             expandedMaxHeightFactor < 1,
         'expandedMaxHeightFactor must be >= maxHeightFactor and < 1',
       );

  /// Default viewport height cap when collapsed, keeping more than half the
  /// book page visible on a phone.
  static const double defaultMaxHeightFactor = 0.45;

  /// Default viewport height cap when expanded via **More**.
  static const double defaultExpandedMaxHeightFactor = 0.70;

  /// Maximum width of the sheet on wide viewports.
  static const double maxWidth = 600;

  /// The word or short phrase the reader selected.
  final String query;

  /// The matched dictionary headword; falls back to [query] when empty.
  final String word;

  /// Inflected form the lookup resolved from (for example `"running"` when
  /// [word] is `"run"`).
  final String? matchedFrom;

  /// Optional IPA pronunciation string.
  final String? ipa;

  /// Part-of-speech sense groups returned for [word].
  final List<BookLookupEntryItem> entries;

  /// Optional source and license attribution revealed when [expanded].
  final BookLookupAttributionItem? attribution;

  /// Installed language packs available for switching (shown when >= 2).
  final List<BookLookupLanguageOption> languages;

  /// Currently active dictionary language code.
  final String? activeLanguageCode;

  /// Plain-English language name shown in missing-pack and not-found states.
  final String languageName;

  /// Whether a lookup is currently loading.
  final bool isLoading;

  /// Whether no dictionary pack is installed for [languageName].
  final bool packMissing;

  /// Plain-words instructions shown under the missing-pack heading.
  final String missingPackInstructions;

  /// Whether a dictionary pack is installed but has no entry for [query].
  final bool notFound;

  /// User-facing error copy composed by the app's `Errors` helper.
  final String? error;

  /// Whether all senses, examples, synonyms, and attribution are expanded.
  final bool expanded;

  /// Active reader typography and page colors.
  final BookReaderStyle style;

  /// Viewport height cap when collapsed.
  final double maxHeightFactor;

  /// Viewport height cap when expanded.
  final double expandedMaxHeightFactor;

  /// Called when the reader dismisses the sheet.
  final VoidCallback onClose;

  /// Called when the reader taps **More** or **Less**.
  final VoidCallback? onToggleExpanded;

  /// Called when the reader taps a language switch pill.
  final ValueChanged<String>? onSelectLanguage;

  /// Called when the reader taps **Search in book**; null omits the button.
  final VoidCallback? onSearchInBook;

  /// Called when the reader taps **Search the web**; null omits the button.
  final VoidCallback? onSearchWeb;

  /// Called when an admin taps **Open Settings** in the missing-pack state.
  final VoidCallback? onOpenSettings;

  /// Called when the reader taps **Try again** in the error state.
  final VoidCallback? onRetry;

  int get _totalSenses =>
      entries.fold(0, (sum, entry) => sum + entry.senses.length);

  bool get _hasExtraDetails {
    if (entries.isEmpty) return false;
    if (_totalSenses > BookLookupSheetBody.compactSenseLimit) return true;
    if (attribution != null) return true;
    for (final entry in entries) {
      for (final sense in entry.senses) {
        if ((sense.example?.trim().isNotEmpty ?? false) ||
            sense.synonyms.isNotEmpty) {
          return true;
        }
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final textTheme = Theme.of(context).textTheme;
    final surfaceColor = style.pageColor ?? tokens.card;
    final textColor = style.textColor ?? tokens.foreground;
    final accentColor = style.linkColor ?? tokens.primary;
    final mutedColor = style.textColor == null
        ? tokens.secondaryForeground
        : textColor.withValues(alpha: 0.7);
    final borderColor = style.pageColor != null && style.textColor != null
        ? Color.lerp(style.pageColor, style.textColor, 0.18)!
        : tokens.border;

    final baseBody = (textTheme.bodyMedium ?? const TextStyle()).copyWith(
      color: textColor,
      fontFamily: style.fontFamily,
      height: 1.45,
    );
    final mutedStyle = (textTheme.bodySmall ?? const TextStyle()).copyWith(
      color: mutedColor,
      fontFamily: style.fontFamily,
      height: 1.4,
    );
    final posStyle = (textTheme.labelMedium ?? const TextStyle()).copyWith(
      color: mutedColor,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.3,
    );

    final heading = word.trim().isNotEmpty ? word.trim() : query.trim();
    final from = matchedFrom?.trim() ?? '';
    final subtitle =
        from.isNotEmpty && from.toLowerCase() != heading.toLowerCase()
        ? 'Form of $heading (from "$from")'
        : null;
    final hasDefinition =
        !isLoading &&
        !packMissing &&
        !notFound &&
        error == null &&
        entries.isNotEmpty;
    final activeFactor = QuarkReaderPanel.heightFactorOf(
      context,
      expanded ? expandedMaxHeightFactor : maxHeightFactor,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < QuarkAppBar.compactBreakpoint;
        final maxHeight = constraints.maxHeight.isFinite
            ? constraints.maxHeight * activeFactor
            : 320.0;
        final shape = RoundedRectangleBorder(
          borderRadius: compact
              ? BorderRadius.vertical(top: Radius.circular(tokens.radiusLg))
              : BorderRadius.circular(tokens.radiusLg),
          side: BorderSide(color: borderColor),
        );
        return Padding(
          padding: compact ? EdgeInsets.zero : EdgeInsets.all(tokens.spacingMd),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: compact ? double.infinity : maxWidth,
              maxHeight: maxHeight,
            ),
            child: Semantics(
              container: true,
              label: 'Dictionary lookup for $heading',
              child: Material(
                key: const ValueKey('book_lookup_sheet'),
                color: surfaceColor,
                elevation: 4,
                shape: shape,
                clipBehavior: Clip.antiAlias,
                child: SafeArea(
                  top: false,
                  bottom: compact,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      BookLookupSheetHeader(
                        title: heading,
                        ipa: hasDefinition ? ipa : null,
                        subtitle: hasDefinition ? subtitle : null,
                        languages: languages,
                        activeLanguageCode: activeLanguageCode,
                        onSelectLanguage: onSelectLanguage,
                        surfaceColor: surfaceColor,
                        textColor: textColor,
                        mutedColor: mutedColor,
                        accentColor: accentColor,
                        borderColor: borderColor,
                        onClose: onClose,
                      ),
                      Divider(height: 1, thickness: 1, color: borderColor),
                      Flexible(
                        child: BookLookupSheetBody(
                          query: query,
                          languageName: languageName,
                          entries: entries,
                          expanded: expanded,
                          isLoading: isLoading,
                          packMissing: packMissing,
                          missingPackInstructions: missingPackInstructions,
                          notFound: notFound,
                          error: error,
                          attribution: attribution,
                          bodyStyle: baseBody,
                          mutedStyle: mutedStyle,
                          posStyle: posStyle,
                          accentColor: accentColor,
                          onRetry: onRetry,
                        ),
                      ),
                      BookLookupSheetFooter(
                        borderColor: borderColor,
                        accentColor: accentColor,
                        mutedColor: mutedColor,
                        expanded: expanded,
                        canExpand: hasDefinition && _hasExtraDetails,
                        totalSenses: _totalSenses,
                        onOpenSettings: packMissing ? onOpenSettings : null,
                        onToggleExpanded: onToggleExpanded,
                        onSearchInBook: packMissing ? null : onSearchInBook,
                        onSearchWeb: onSearchWeb,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
