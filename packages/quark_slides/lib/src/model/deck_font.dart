import '../format/json_fields.dart';

/// One style of a typeface a presentation carries with it: the font file at
/// [source], which the host app registers under [family] so runs naming that
/// family draw in it.
///
/// A PowerPoint import writes one for each embedded font whose license
/// allows it to be used for editing. The package never loads a font: like a
/// picture's, [source] is a Quark file path the host app fetches.
///
/// ```dart
/// const DeckFont(family: 'Inter', bold: true, source: 'Talk_media/Inter-Bold.ttf');
/// ```
class DeckFont {
  /// Creates a deck font; [bold] and [italic] say which style it is.
  const DeckFont({
    required this.family,
    required this.source,
    this.bold = false,
    this.italic = false,
    this.extra = const {},
  });

  /// The typeface name runs use as their `fontFamily`.
  final String family;

  /// Whether this is the family's bold style.
  final bool bold;

  /// Whether this is the family's italic style.
  final bool italic;

  /// The font file, a path relative to the files root of the device the
  /// presentation is on.
  final String source;

  /// Fields a newer writer added that this version does not read, kept so
  /// they survive a save.
  final JsonMap extra;

  static const _known = {'family', 'bold', 'italic', 'source'};

  /// Reads a deck font from its `.qslide` object at [path].
  factory DeckFont.fromJson(Object? value, String path) {
    final json = asObject(value, path);
    return DeckFont(
      family: requireString(json, 'family', path),
      bold: optionalBool(json, 'bold', path, false),
      italic: optionalBool(json, 'italic', path, false),
      source: requireString(json, 'source', path),
      extra: unknownFields(json, _known),
    );
  }

  /// The deck font as its `.qslide` object; [bold] and [italic] are left
  /// out when false.
  JsonMap toJson() => {
    ...extra,
    'family': family,
    if (bold) 'bold': true,
    if (italic) 'italic': true,
    'source': source,
  };

  @override
  bool operator ==(Object other) =>
      other is DeckFont &&
      other.family == family &&
      other.bold == bold &&
      other.italic == italic &&
      other.source == source &&
      jsonEquals(other.extra, extra);

  @override
  int get hashCode =>
      Object.hash(family, bold, italic, source, jsonHash(extra));

  @override
  String toString() =>
      'DeckFont($family${bold ? ' bold' : ''}'
      '${italic ? ' italic' : ''}, $source)';
}
