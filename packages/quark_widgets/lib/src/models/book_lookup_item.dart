import 'package:material_ui/material_ui.dart';

/// One concise definition sense shown inside `QuarkBookLookupSheet`.
@immutable
class BookLookupSenseItem {
  /// Creates a sense with its [gloss] and optional [example] and [synonyms].
  const BookLookupSenseItem({
    required this.gloss,
    this.example,
    this.synonyms = const [],
  });

  /// Plain-language definition text.
  final String gloss;

  /// Optional short example sentence shown when the sheet is expanded.
  final String? example;

  /// Optional short list of synonyms shown when the sheet is expanded.
  final List<String> synonyms;
}

/// A part-of-speech section (such as `verb` or `noun`) inside
/// `QuarkBookLookupSheet`.
@immutable
class BookLookupEntryItem {
  /// Creates a part-of-speech section with its [pos] heading and [senses].
  const BookLookupEntryItem({required this.pos, required this.senses});

  /// Part-of-speech label, such as `verb` or `noun`.
  final String pos;

  /// Ordered senses for this part of speech.
  final List<BookLookupSenseItem> senses;
}

/// Source and license attribution shown at the bottom of an expanded
/// `QuarkBookLookupSheet`.
@immutable
class BookLookupAttributionItem {
  /// Creates an attribution footer entry.
  const BookLookupAttributionItem({
    required this.source,
    required this.license,
    this.licenseUrl,
  });

  /// Human-readable dictionary source name (for example `Wiktionary`).
  final String source;

  /// Open data license identifier (for example `CC-BY-SA 4.0`).
  final String license;

  /// Optional URL to the license text.
  final String? licenseUrl;

  /// Compact one-line attribution string.
  String get summary => source.isNotEmpty && license.isNotEmpty
      ? '$source · $license'
      : '$source$license';
}

/// One installed dictionary language selectable from the header of
/// `QuarkBookLookupSheet`.
@immutable
class BookLookupLanguageOption {
  /// Creates a language pill option.
  const BookLookupLanguageOption({required this.code, required this.label});

  /// Pack language code (for example `en`, `es`, `fr`).
  final String code;

  /// Short uppercase label shown on the pill (for example `EN`).
  final String label;
}
