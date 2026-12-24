// cspell:ignore Bokmål leftmin rightmin Kuiken Dominik Wujastyk Toal

/// Metadata and BCP-47 resolution for a bundled `hyph-utf8` hyphenation
/// language (#4858).
///
/// Only permissive-licensed pattern sets (MIT, BSD-3-Clause, or GNU
/// All-Permissive) are bundled. Languages without bundled patterns — including
/// missing, `"und"`, and non-hyphenating scripts such as CJK, Arabic, Hebrew,
/// and Thai — resolve to `null` so Quark never inserts English breaks into
/// another language.
class BookHyphenationLanguage {
  /// Creates a bundled language definition.
  const BookHyphenationLanguage({
    required this.id,
    required this.name,
    required this.leftMin,
    required this.rightMin,
    required this.license,
    this.hasExceptions = false,
  });

  /// Canonical pattern identifier matching `assets/patterns/<id>.pat.txt`.
  final String id;

  /// Human-readable language name.
  final String name;

  /// Minimum letters left before the first hyphenation break (TeX `leftmin`).
  final int leftMin;

  /// Minimum letters kept after the last hyphenation break (TeX `rightmin`).
  final int rightMin;

  /// Upstream pattern license identifier (verbatim notices in `LICENSES.md`).
  final String license;

  /// Whether `assets/patterns/<id>.hyp.txt` ships beside `<id>.pat.txt`.
  final bool hasExceptions;

  /// Flutter asset key for this language's `.pat.txt` file.
  String get patternsAsset =>
      'packages/quark_hyphenation/assets/patterns/$id.pat.txt';

  /// Flutter asset key for this language's `.hyp.txt` file, or null when none
  /// ships for this language.
  String? get exceptionsAsset => hasExceptions
      ? 'packages/quark_hyphenation/assets/patterns/$id.hyp.txt'
      : null;

  /// English (US) — Gerard D.C. Kuiken / Liang (GNU All-Permissive).
  static const BookHyphenationLanguage enUs = BookHyphenationLanguage(
    id: 'en-us',
    name: 'English (US)',
    leftMin: 2,
    rightMin: 3,
    license: 'All-Permissive',
    hasExceptions: true,
  );

  /// English (UK) — Dominik Wujastyk, Graham Toal (MIT).
  static const BookHyphenationLanguage enGb = BookHyphenationLanguage(
    id: 'en-gb',
    name: 'English (UK)',
    leftMin: 2,
    rightMin: 3,
    license: 'MIT',
    hasExceptions: true,
  );

  /// German (1996 orthography reform) — MIT.
  static const BookHyphenationLanguage de1996 = BookHyphenationLanguage(
    id: 'de-1996',
    name: 'German',
    leftMin: 2,
    rightMin: 2,
    license: 'MIT',
  );

  /// French — MIT.
  static const BookHyphenationLanguage fr = BookHyphenationLanguage(
    id: 'fr',
    name: 'French',
    leftMin: 2,
    rightMin: 2,
    license: 'MIT',
  );

  /// Spanish — MIT/X11.
  static const BookHyphenationLanguage es = BookHyphenationLanguage(
    id: 'es',
    name: 'Spanish',
    leftMin: 2,
    rightMin: 2,
    license: 'MIT',
  );

  /// Italian — MIT / LPPL dual.
  static const BookHyphenationLanguage it = BookHyphenationLanguage(
    id: 'it',
    name: 'Italian',
    leftMin: 2,
    rightMin: 2,
    license: 'MIT',
  );

  /// Portuguese — BSD-3-Clause.
  static const BookHyphenationLanguage pt = BookHyphenationLanguage(
    id: 'pt',
    name: 'Portuguese',
    leftMin: 2,
    rightMin: 3,
    license: 'BSD-3-Clause',
    hasExceptions: true,
  );

  /// Dutch — MIT.
  static const BookHyphenationLanguage nl = BookHyphenationLanguage(
    id: 'nl',
    name: 'Dutch',
    leftMin: 2,
    rightMin: 2,
    license: 'MIT',
    hasExceptions: true,
  );

  /// Polish — MIT / LPPL dual.
  static const BookHyphenationLanguage pl = BookHyphenationLanguage(
    id: 'pl',
    name: 'Polish',
    leftMin: 2,
    rightMin: 2,
    license: 'MIT',
    hasExceptions: true,
  );

  /// Danish — MIT / LPPL dual.
  static const BookHyphenationLanguage da = BookHyphenationLanguage(
    id: 'da',
    name: 'Danish',
    leftMin: 2,
    rightMin: 2,
    license: 'MIT',
  );

  /// Norwegian Bokmål — GNU All-Permissive.
  static const BookHyphenationLanguage nb = BookHyphenationLanguage(
    id: 'nb',
    name: 'Norwegian Bokmål',
    leftMin: 2,
    rightMin: 2,
    license: 'All-Permissive',
    hasExceptions: true,
  );

  /// Finnish — permissive free-distribution notice.
  static const BookHyphenationLanguage fi = BookHyphenationLanguage(
    id: 'fi',
    name: 'Finnish',
    leftMin: 2,
    rightMin: 2,
    license: 'Permissive',
  );

  /// Ukrainian — MIT / LPPL dual.
  static const BookHyphenationLanguage uk = BookHyphenationLanguage(
    id: 'uk',
    name: 'Ukrainian',
    leftMin: 2,
    rightMin: 2,
    license: 'MIT',
  );

  /// All 13 permissive-licensed Tier 1 languages bundled in this package.
  static const List<BookHyphenationLanguage> supported = [
    enUs,
    enGb,
    de1996,
    fr,
    es,
    it,
    pt,
    nl,
    pl,
    da,
    nb,
    fi,
    uk,
  ];

  static final Map<String, BookHyphenationLanguage> _byId = {
    for (final lang in supported) lang.id: lang,
  };

  /// Returns the language for exact canonical [id], or `null` when unknown.
  static BookHyphenationLanguage? byId(String id) => _byId[id];

  static const Set<String> _gbRegions = {'gb', 'au', 'nz', 'ie', 'za'};

  /// Resolves a book's BCP-47 metadata language [tag] to a supported bundled
  /// language, or returns `null` when [tag] is empty, `"und"`, `"mul"`, or
  /// unsupported.
  ///
  /// For bare `"en"`, [deviceCountryCode] chooses [enGb] for GB/AU/NZ/IE/ZA
  /// and [enUs] otherwise. Never guesses English when [tag] is blank or
  /// unrecognized.
  static BookHyphenationLanguage? resolve(
    String? tag, {
    String? deviceCountryCode,
  }) {
    if (tag == null) return null;
    final cleaned = tag.trim().toLowerCase().replaceAll('_', '-');
    if (cleaned.isEmpty) return null;

    final subtags = cleaned.split('-').where((s) => s.isNotEmpty).toList();
    if (subtags.isEmpty) return null;

    final primary = subtags.first;
    if (primary == 'und' || primary == 'mul') return null;

    // Skip optional 4-letter ISO 15924 script subtag (e.g. en-Latn-GB).
    String? region;
    for (var i = 1; i < subtags.length; i++) {
      final sub = subtags[i];
      if (sub.length == 4 && _isAsciiAlpha(sub)) continue;
      region = sub;
      break;
    }

    switch (primary) {
      case 'en':
        if (region != null) {
          if (_gbRegions.contains(region)) return enGb;
          if (region == 'us' || region == 'ca') return enUs;
        }
        final deviceRegion = deviceCountryCode?.trim().toLowerCase();
        return deviceRegion != null && _gbRegions.contains(deviceRegion)
            ? enGb
            : enUs;
      case 'de':
        return de1996;
      case 'fr':
        return fr;
      case 'es':
        return es;
      case 'it':
        return it;
      case 'pt':
        return pt;
      case 'nl':
        return nl;
      case 'pl':
        return pl;
      case 'da':
        return da;
      case 'nb':
      case 'no':
        return nb;
      case 'fi':
        return fi;
      case 'uk':
        return uk;
      default:
        return null;
    }
  }

  static bool _isAsciiAlpha(String s) {
    for (var i = 0; i < s.length; i++) {
      final c = s.codeUnitAt(i);
      if (c < 0x61 || c > 0x7A) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) =>
      other is BookHyphenationLanguage && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'BookHyphenationLanguage($id)';
}
