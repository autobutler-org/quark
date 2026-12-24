import 'package:quark_hyphenation/quark_hyphenation.dart';
import 'package:quark_widgets/quark_widgets.dart' show BookHyphenator;

/// Lazily loads a [BookHyphenator] for a book's BCP-47 metadata language tag,
/// or returns `null` when the language has no bundled patterns (#4858).
typedef LoadBookHyphenatorFn =
    Future<BookHyphenator?> Function(
      String languageTag, {
      String? deviceCountryCode,
    });

/// Resolves the canonical bundled hyphenation language id for [languageTag],
/// or returns `null` when [languageTag] is empty or unsupported (#4858).
String? resolveBookHyphenationLanguageId(
  String? languageTag, {
  String? deviceCountryCode,
}) => BookHyphenationLanguage.resolve(
  languageTag,
  deviceCountryCode: deviceCountryCode,
)?.id;

/// Loads the `hyph-utf8` hyphenation dictionary for [languageTag] lazily
/// through [BookHyphenationRegistry.shared] and wraps it as a
/// [BookHyphenator] for `QuarkBookView` (#4858).
Future<BookHyphenator?> loadBookHyphenator(
  String languageTag, {
  String? deviceCountryCode,
}) async {
  final engine = await BookHyphenationRegistry.shared.loadForTag(
    languageTag,
    deviceCountryCode: deviceCountryCode,
  );
  if (engine == null) return null;
  return BookHyphenator(
    languageId: engine.languageId,
    breakOffsets: engine.breakOffsetsForText,
  );
}
