// cspell:ignore Bokmål

/// The language a remembered subtitle choice names for a track whose file
/// name carries none.
const untaggedSubtitleLanguage = 'und';

/// The English name of the ISO 639-1 codes the Quark reads from subtitle
/// file names (`internal/playback/subtitles.go`).
const _languageNames = {
  'ar': 'Arabic',
  'bg': 'Bulgarian',
  'ca': 'Catalan',
  'cs': 'Czech',
  'da': 'Danish',
  'de': 'German',
  'el': 'Greek',
  'en': 'English',
  'es': 'Spanish',
  'fa': 'Persian',
  'fi': 'Finnish',
  'fr': 'French',
  'he': 'Hebrew',
  'hi': 'Hindi',
  'hr': 'Croatian',
  'hu': 'Hungarian',
  'id': 'Indonesian',
  'is': 'Icelandic',
  'it': 'Italian',
  'ja': 'Japanese',
  'ko': 'Korean',
  'ms': 'Malay',
  'nb': 'Norwegian Bokmål',
  'nl': 'Dutch',
  'nn': 'Norwegian Nynorsk',
  'no': 'Norwegian',
  'pl': 'Polish',
  'pt': 'Portuguese',
  'ro': 'Romanian',
  'ru': 'Russian',
  'sk': 'Slovak',
  'sr': 'Serbian',
  'sv': 'Swedish',
  'th': 'Thai',
  'tl': 'Tagalog',
  'tr': 'Turkish',
  'uk': 'Ukrainian',
  'vi': 'Vietnamese',
  'zh': 'Chinese',
};

/// The name a subtitle picker shows for the language tag [tag]: "English"
/// for `en`, "Portuguese (BR)" for `pt-br`, and the tag itself, uppercased,
/// for a language the table does not know.
String languageName(String tag) {
  final dash = tag.indexOf('-');
  final primary = dash < 0 ? tag : tag.substring(0, dash);
  final name = _languageNames[primary];
  if (name == null) return tag.toUpperCase();
  return dash < 0 ? name : '$name (${tag.substring(dash + 1).toUpperCase()})';
}
