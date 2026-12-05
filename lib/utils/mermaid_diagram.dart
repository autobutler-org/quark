import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The Flutter asset of the page that draws a Mermaid diagram (#4523). It
/// loads the pinned `mermaid.min.js` beside it, never anything from the
/// network.
const String mermaidDiagramPage = 'assets/mermaid/diagram.html';

/// The fonts a diagram is drawn in. The page cannot reach the app's own
/// fonts, so it asks for the platform's.
const String mermaidFontFamily =
    'system-ui, -apple-system, "Segoe UI", Roboto, sans-serif';

/// The request [mermaidDiagramPage] draws: the diagram's [source], colored
/// from [tokens] so it matches the app's light or dark theme rather than
/// Mermaid's own palette.
Map<String, Object> mermaidRequest({
  required String source,
  required QuarkTokens tokens,
  required Brightness brightness,
}) {
  // Mermaid's base theme reads only hex colors and derives the rest from
  // these.
  String hex(Color color) =>
      '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
  return {
    'source': source,
    'dark': brightness == Brightness.dark,
    'fontFamily': mermaidFontFamily,
    'themeVariables': {
      'darkMode': brightness == Brightness.dark,
      'fontFamily': mermaidFontFamily,
      'background': hex(tokens.background),
      'primaryColor': hex(tokens.card),
      'primaryTextColor': hex(tokens.foreground),
      'primaryBorderColor': hex(tokens.border),
      'secondaryColor': hex(tokens.sidebar),
      'tertiaryColor': hex(tokens.background),
      'lineColor': hex(tokens.mutedForeground),
      'textColor': hex(tokens.foreground),
      'edgeLabelBackground': hex(tokens.background),
    },
  };
}

/// What [mermaidDiagramPage] reported in [message]: the drawn diagram's
/// height in logical pixels, or that it could not draw it. A message it did
/// not send, or one that does not parse, reports neither.
({double? height, bool failed}) parseMermaidMessage(String message) {
  const nothing = (height: null, failed: false);
  final Object? decoded;
  try {
    decoded = jsonDecode(message);
  } on FormatException {
    return nothing;
  }
  if (decoded is! Map<String, Object?>) return nothing;
  if (decoded['error'] == true) return (height: null, failed: true);
  final height = decoded['height'];
  return height is num && height >= 0
      ? (height: height.toDouble(), failed: false)
      : nothing;
}
