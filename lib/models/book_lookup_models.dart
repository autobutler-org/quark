// cspell:ignore Español
import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One `.qdict` dictionary pack installed on the Quark (#4879).
@immutable
class BookLookupPack {
  /// Creates an installed dictionary pack record.
  const BookLookupPack({
    required this.id,
    required this.name,
    this.nativeName = '',
    this.kind = 'monolingual',
    this.version = '',
    this.bytes = 0,
    this.entries = 0,
    this.forms = 0,
    this.source = '',
    this.license = '',
    this.licenseUrl = '',
    this.installedAt,
  });

  /// Parses one element of `GET /api/v1/books/dictionaries`.
  factory BookLookupPack.fromJson(Map<String, dynamic> json) {
    final installedAt = DateTime.tryParse(json['installedAt'] as String? ?? '');
    return BookLookupPack(
      id: (json['id'] as String? ?? '').trim(),
      name: (json['name'] as String? ?? '').trim(),
      nativeName: (json['nativeName'] as String? ?? '').trim(),
      kind: (json['kind'] as String? ?? 'monolingual').trim(),
      version: (json['version'] as String? ?? '').trim(),
      bytes: (json['bytes'] as num?)?.toInt() ?? 0,
      entries: (json['entries'] as num?)?.toInt() ?? 0,
      forms: (json['forms'] as num?)?.toInt() ?? 0,
      source: (json['source'] as String? ?? '').trim(),
      license: (json['license'] as String? ?? '').trim(),
      licenseUrl: (json['licenseUrl'] as String? ?? '').trim(),
      installedAt: installedAt == null || installedAt.year < 2000
          ? null
          : installedAt,
    );
  }

  /// Language pack identifier (for example `en`, `es`, `fr`).
  final String id;

  /// Human-readable English language name (for example `English`).
  final String name;

  /// Native language name (for example `Español`).
  final String nativeName;

  /// Pack kind: `monolingual` or `bilingual`.
  final String kind;

  /// Pack build version string.
  final String version;

  /// Size of the `.qdict` file on disk in bytes.
  final int bytes;

  /// Count of headword entries in the pack.
  final int entries;

  /// Count of inflected-form aliases in the pack.
  final int forms;

  /// Dictionary source attribution (for example `Wiktionary (via Kaikki.org)`).
  final String source;

  /// Open license identifier (for example `CC-BY-SA 4.0`).
  final String license;

  /// URL to the license text.
  final String licenseUrl;

  /// When the pack was installed on disk.
  final DateTime? installedAt;
}

/// The parsed response of `POST /api/v1/books/dictionary/lookup` (#4879).
@immutable
class BookLookupResponseData {
  /// Creates a lookup response.
  const BookLookupResponseData({
    required this.found,
    required this.packMissing,
    required this.query,
    required this.lang,
    this.word = '',
    this.matchedFrom,
    this.ipa,
    this.entries = const [],
    this.attribution,
    this.installedLanguages = const [],
  });

  /// Parses the JSON body of `POST /api/v1/books/dictionary/lookup`.
  factory BookLookupResponseData.fromJson(Map<String, dynamic> json) {
    final rawEntries = json['entries'];
    final entries = <BookLookupEntryItem>[];
    if (rawEntries is List) {
      for (final item in rawEntries) {
        if (item is! Map<String, dynamic>) continue;
        final rawSenses = item['senses'];
        final senses = <BookLookupSenseItem>[];
        if (rawSenses is List) {
          for (final s in rawSenses) {
            if (s is! Map<String, dynamic>) continue;
            final gloss = (s['gloss'] as String? ?? '').trim();
            if (gloss.isEmpty) continue;
            final example = (s['example'] as String?)?.trim();
            final rawSynonyms = s['synonyms'];
            final synonyms = <String>[
              if (rawSynonyms is List)
                for (final syn in rawSynonyms)
                  if (syn is String && syn.trim().isNotEmpty) syn.trim(),
            ];
            senses.add(
              BookLookupSenseItem(
                gloss: gloss,
                example: (example != null && example.isNotEmpty)
                    ? example
                    : null,
                synonyms: synonyms,
              ),
            );
          }
        }
        if (senses.isNotEmpty) {
          entries.add(
            BookLookupEntryItem(
              pos: (item['pos'] as String? ?? '').trim(),
              senses: senses,
            ),
          );
        }
      }
    }

    final rawAttr = json['attribution'];
    BookLookupAttributionItem? attribution;
    if (rawAttr is Map<String, dynamic>) {
      final source = (rawAttr['source'] as String? ?? '').trim();
      final license = (rawAttr['license'] as String? ?? '').trim();
      final licenseUrl = (rawAttr['licenseUrl'] as String?)?.trim();
      if (source.isNotEmpty || license.isNotEmpty) {
        attribution = BookLookupAttributionItem(
          source: source,
          license: license,
          licenseUrl: (licenseUrl != null && licenseUrl.isNotEmpty)
              ? licenseUrl
              : null,
        );
      }
    }

    final rawLangs = json['installedLanguages'];
    final installedLanguages = <String>[
      if (rawLangs is List)
        for (final lang in rawLangs)
          if (lang is String && lang.trim().isNotEmpty) lang.trim(),
    ];

    final matchedFrom = (json['matchedFrom'] as String?)?.trim();
    final ipa = (json['ipa'] as String?)?.trim();

    return BookLookupResponseData(
      found: json['found'] as bool? ?? false,
      packMissing: json['packMissing'] as bool? ?? false,
      query: (json['query'] as String? ?? '').trim(),
      lang: (json['lang'] as String? ?? '').trim(),
      word: (json['word'] as String? ?? '').trim(),
      matchedFrom: (matchedFrom != null && matchedFrom.isNotEmpty)
          ? matchedFrom
          : null,
      ipa: (ipa != null && ipa.isNotEmpty) ? ipa : null,
      entries: entries,
      attribution: attribution,
      installedLanguages: installedLanguages,
    );
  }

  /// Whether a matching dictionary entry was found.
  final bool found;

  /// Whether no dictionary pack is installed for [lang].
  final bool packMissing;

  /// Normalized word or phrase that was queried.
  final String query;

  /// Pack language code that answered the lookup (or was missing).
  final String lang;

  /// Matched base headword (for example `run` when querying `running`).
  final String word;

  /// Original queried inflected form when resolved via an alias or fallback.
  final String? matchedFrom;

  /// IPA pronunciation when present in the pack.
  final String? ipa;

  /// Part-of-speech sense groups for [word].
  final List<BookLookupEntryItem> entries;

  /// Source and license attribution from the `.qdict` pack metadata.
  final BookLookupAttributionItem? attribution;

  /// Language codes of all dictionary packs currently installed on the Quark.
  final List<String> installedLanguages;
}
