/// Where a photo map draws its tiles from (#3557). Whichever it is learns
/// only which area is on screen, never where a photo was taken.
///
/// Each value's [name] is also its wire form: `quark`, `openStreetMap` and
/// `custom`, as the Quark's photo map settings spell them.
enum PhotoMapTileSource {
  /// The Quark's own offline tile pack: no third party sees anything. The
  /// default.
  quark,

  /// OpenStreetMap's public tile servers, under their tile usage policy. Off
  /// unless the person opts in, since it tells OpenStreetMap which area is
  /// being looked at.
  openStreetMap,

  /// A tile server the household runs, by its `{z}/{x}/{y}` URL template.
  custom;

  /// The source [value] names, or null for anything else.
  static PhotoMapTileSource? parse(Object? value) => values.asNameMap()[value];

  /// Whether [template] is a tile URL a photo map can draw from: an http or
  /// https address with a host that names `{z}`, `{x}` and `{y}`, with no
  /// spaces, at most [maxTemplateLength] long.
  static bool isValidTemplate(String template) {
    if (template.length > maxTemplateLength) return false;
    if (template.contains(RegExp(r'\s'))) return false;
    if (!['{z}', '{x}', '{y}'].every(template.contains)) return false;
    final uri = Uri.tryParse(template);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  /// The longest tile URL template [isValidTemplate] accepts.
  static const maxTemplateLength = 2048;
}
