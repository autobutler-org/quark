import 'package:material_ui/material_ui.dart';

import '../../models/book_hyphenation.dart';
import '../quark_document.dart';

/// How the document block parts draw text, and where a tapped link goes.
///
/// `QuarkDocumentView` builds one from the theme and `QuarkBookView` builds
/// one from the reader's style, so both views draw blocks with the same parts.
@immutable
class DocumentTextStyle {
  /// Creates a text style for the block parts.
  const DocumentTextStyle({
    required this.body,
    required this.headings,
    required this.linkColor,
    required this.mutedColor,
    this.align = TextAlign.left,
    this.hyphenator,
    this.firstLineIndent = 0,
    this.linkKeyPrefix = 'document_link_',
    this.onRunTap,
  }) : assert(headings.length == 6, 'One style per heading level.');

  /// The body text style for paragraphs, list items, and table cells.
  final TextStyle body;

  /// The styles of heading levels 1 through 6, in order.
  final List<TextStyle> headings;

  /// The color of link text and its underline.
  final Color linkColor;

  /// The color of secondary marks: list markers, quote rules, scene breaks.
  final Color mutedColor;

  /// The alignment of a block whose source alignment is left, the default.
  final TextAlign align;

  /// Optional layout-time hyphenator applied to justified prose (#4858).
  final BookHyphenator? hyphenator;

  /// The indent of each paragraph's first line, in logical pixels before the
  /// system text size scales it.
  final double firstLineIndent;

  /// The prefix of each link's key, followed by the run's link index.
  final String linkKeyPrefix;

  /// Called with a run that has a link or a book locator when it is tapped;
  /// null leaves links inert.
  final ValueChanged<QuarkDocumentRun>? onRunTap;

  /// The text alignment for a block's source [alignment].
  TextAlign alignFor(QuarkDocumentAlignment alignment) => switch (alignment) {
    QuarkDocumentAlignment.left => align,
    QuarkDocumentAlignment.center => TextAlign.center,
    QuarkDocumentAlignment.right => TextAlign.right,
    QuarkDocumentAlignment.justify => TextAlign.justify,
  };

  /// Returns this style with [hyphenator] cleared, used for blocks that never
  /// auto-hyphenate (such as table cells).
  DocumentTextStyle withoutHyphenator() => hyphenator == null
      ? this
      : DocumentTextStyle(
          body: body,
          headings: headings,
          linkColor: linkColor,
          mutedColor: mutedColor,
          align: align,
          firstLineIndent: firstLineIndent,
          linkKeyPrefix: linkKeyPrefix,
          onRunTap: onRunTap,
        );
}
