// cspell:ignore FEFF
/// Pure normalization and language helpers for in-reader word lookup (#4879).
///
/// Used by the selection menu to decide when to offer **Look up**, by
/// `BookLookupController` to normalize book language metadata and session cache
/// keys, and by `BookLookupOverlay` to render plain-language install guidance.
library;

/// Maximum words allowed for a selection to offer the **Look up** menu item.
const int bookLookupMaxWords = 4;

/// Maximum characters allowed for a selection to offer the **Look up** menu
/// item.
const int bookLookupMaxChars = 60;

const Map<String, String> _iso639ThreeToTwo = {
  'ara': 'ar',
  'ces': 'cs',
  'chi': 'zh',
  'cze': 'cs',
  'dan': 'da',
  'deu': 'de',
  'dut': 'nl',
  'ell': 'el',
  'eng': 'en',
  'fin': 'fi',
  'fra': 'fr',
  'fre': 'fr',
  'ger': 'de',
  'gre': 'el',
  'heb': 'he',
  'hin': 'hi',
  'hun': 'hu',
  'ind': 'id',
  'ita': 'it',
  'jpn': 'ja',
  'kor': 'ko',
  'lat': 'la',
  'nld': 'nl',
  'nor': 'no',
  'pol': 'pl',
  'por': 'pt',
  'ron': 'ro',
  'rum': 'ro',
  'rus': 'ru',
  'spa': 'es',
  'swe': 'sv',
  'tur': 'tr',
  'ukr': 'uk',
  'vie': 'vi',
  'zho': 'zh',
};

const Map<String, String> _languageNames = {
  'ar': 'Arabic',
  'cs': 'Czech',
  'da': 'Danish',
  'de': 'German',
  'el': 'Greek',
  'en': 'English',
  'es': 'Spanish',
  'fi': 'Finnish',
  'fr': 'French',
  'he': 'Hebrew',
  'hi': 'Hindi',
  'hu': 'Hungarian',
  'id': 'Indonesian',
  'it': 'Italian',
  'ja': 'Japanese',
  'ko': 'Korean',
  'la': 'Latin',
  'nl': 'Dutch',
  'no': 'Norwegian',
  'pl': 'Polish',
  'pt': 'Portuguese',
  'ro': 'Romanian',
  'ru': 'Russian',
  'sv': 'Swedish',
  'tr': 'Turkish',
  'uk': 'Ukrainian',
  'vi': 'Vietnamese',
  'zh': 'Chinese',
};

final RegExp _invisibleChars = RegExp('[\u00AD\u200B\u200C\u200D\uFEFF]');
final RegExp _typographicApostrophes = RegExp('[\u2018\u2019\u02BC\u201B]');
final RegExp _leadingTrim = RegExp(
  r'''^[\s"'“”„«»‹›`()\[\]{}\-–—.,;:!?…¹²³⁰ⁱ⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿ]+''',
);
final RegExp _trailingTrimWithApostrophe = RegExp(
  r'''[\s"'“”„«»‹›`()\[\]{}\-–—.,;:!?…¹²³⁰ⁱ⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿ]+$''',
);
final RegExp _trailingTrimKeepingPossessive = RegExp(
  r'''[\s"“”„«»‹›`()\[\]{}\-–—.,;:!?…¹²³⁰ⁱ⁴⁵⁶⁷⁸⁹⁺⁻⁼⁽⁾ⁿ]+$''',
);
final RegExp _whitespaceRuns = RegExp(r'\s+');
final RegExp _asciiLangCode = RegExp(r'^[a-z]{2,3}$');

/// Cleans selected book text into a compact lookup term, stripping soft
/// hyphens, outer quotes, punctuation, and trailing footnote superscripts while
/// preserving internal hyphens and possessive apostrophes.
String cleanBookLookupSelection(String raw) {
  var cleaned = raw
      .replaceAll(_invisibleChars, '')
      .replaceAll(_typographicApostrophes, "'")
      .trim();
  if (cleaned.isEmpty) return '';

  final hadOuterSingleQuotes =
      cleaned.length >= 2 && cleaned.startsWith("'") && cleaned.endsWith("'");
  cleaned = cleaned.replaceFirst(_leadingTrim, '');
  cleaned = cleaned.replaceFirst(
    hadOuterSingleQuotes
        ? _trailingTrimWithApostrophe
        : _trailingTrimKeepingPossessive,
    '',
  );
  return cleaned.replaceAll(_whitespaceRuns, ' ').trim();
}

/// Whether [raw] is a 1-to-4-word, <= 60-character selection suitable for the
/// **Look up** selection menu action.
bool canLookUpBookSelection(String raw) {
  final cleaned = cleanBookLookupSelection(raw);
  if (cleaned.isEmpty || cleaned.length > bookLookupMaxChars) return false;
  final words = cleaned.split(' ');
  return words.isNotEmpty && words.length <= bookLookupMaxWords;
}

/// Reduces a BCP-47 or ISO-639 tag (such as `en-US`, `en_GB`, `eng`, or
/// `zh-Hant`) to a lowercase primary language code (`en`, `zh`), or empty when
/// missing or invalid.
String normalizeBookLookupLang(String? tag) {
  if (tag == null) return '';
  final cleaned = tag.trim().toLowerCase().replaceAll('_', '-');
  if (cleaned.isEmpty) return '';
  var primary = cleaned.split('-').first;
  primary = _iso639ThreeToTwo[primary] ?? primary;
  if (!_asciiLangCode.hasMatch(primary)) return '';
  return primary;
}

/// Plain-English display name for a dictionary language code (for example `en`
/// -> `English`, `es` -> `Spanish`).
String bookLookupLanguageName(String code) {
  final normalized = normalizeBookLookupLang(code);
  if (normalized.isEmpty) return 'English';
  return _languageNames[normalized] ?? normalized.toUpperCase();
}

/// Plain-language installation guidance shown inside `QuarkBookLookupSheet`
/// when no dictionary pack is installed for [languageName].
String bookLookupMissingPackInstructions({
  required String languageName,
  required bool isAdmin,
}) => isAdmin
    ? 'Install the $languageName dictionary in Settings > Maintenance > Keep '
          'it running so lookups stay completely inside your home.'
    : 'Ask your Quark admin to add the $languageName dictionary in Settings > '
          'Maintenance > Keep it running.';
