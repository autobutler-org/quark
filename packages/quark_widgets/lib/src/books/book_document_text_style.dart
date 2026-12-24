import 'package:material_ui/material_ui.dart';

import '../document_view/quark_document.dart';
import '../document_view/quark_document_view/document_text_style.dart';
import '../models/book_reader_style.dart';
import '../theme/quark_tokens.dart';

/// Builds the [DocumentTextStyle] for book text drawn in [style], using
/// [tokens] and [textTheme] for any color or font family [style] leaves unset.
///
/// Shared by `QuarkBookView` and `QuarkBookNoteSheet` so a footnote reads in
/// the exact same typography and colors as the page it came from.
DocumentTextStyle bookDocumentTextStyle({
  required BookReaderStyle style,
  required QuarkTokens tokens,
  required TextTheme textTheme,
  required String linkKeyPrefix,
  double? firstLineIndent,
  ValueChanged<QuarkDocumentRun>? onRunTap,
}) {
  final textColor = style.textColor ?? tokens.foreground;
  final body = (textTheme.bodyLarge ?? const TextStyle()).copyWith(
    fontFamily: style.fontFamily,
    fontSize: style.fontSize,
    fontWeight: style.fontWeight,
    height: style.lineHeight,
    letterSpacing: style.letterSpacing,
    wordSpacing: style.wordSpacing,
    color: textColor,
  );
  final mutedColor = style.textColor == null
      ? tokens.secondaryForeground
      : textColor.withValues(alpha: 0.7);
  final linkColor = style.linkColor ?? tokens.primary;
  final headings = [
    for (final (level, scale) in const [
      1.6,
      1.4,
      1.25,
      1.15,
      1.05,
      1.0,
    ].indexed)
      body.copyWith(
        fontSize: style.fontSize * scale,
        fontWeight: FontWeight.w600,
        height: 1.3,
        color: level == 5 ? mutedColor : textColor,
      ),
  ];
  return DocumentTextStyle(
    body: body,
    headings: headings,
    linkColor: linkColor,
    mutedColor: mutedColor,
    align: switch (style.textAlign) {
      BookTextAlign.left => TextAlign.left,
      BookTextAlign.justify => TextAlign.justify,
    },
    hyphenator: style.hyphenator,
    firstLineIndent: firstLineIndent ?? style.paragraphIndent * style.fontSize,
    linkKeyPrefix: linkKeyPrefix,
    onRunTap: onRunTap,
  );
}
