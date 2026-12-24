import 'package:material_ui/material_ui.dart';

import '../../books/quark_book_view/book_hyphenation_runs.dart';
import '../../theme/quark_tokens.dart';
import '../quark_document.dart';
import 'document_link.dart';
import 'document_text_style.dart';

/// Styled runs in one document paragraph, heading, or list item.
///
/// A run with a web link or a book locator is drawn in the link color and
/// reported through [DocumentTextStyle.onRunTap]; a note reference is drawn
/// raised and smaller. Small capitals are drawn as capitals at a smaller size,
/// so they look the same in every font.
class DocumentRunText extends StatelessWidget {
  /// Creates run text.
  const DocumentRunText({
    required this.runs,
    required this.text,
    this.style,
    this.textAlign = TextAlign.start,
    this.firstLineIndent = 0,
    this.isHeading = false,
    this.hyphenBreakOffsets,
    this.trailingHyphen = false,
    super.key,
  });

  /// Runs in source order.
  final List<QuarkDocumentRun> runs;

  /// The view's text style and link handling.
  final DocumentTextStyle text;

  /// The base style of these runs; null uses [DocumentTextStyle.body].
  final TextStyle? style;

  /// The paragraph's horizontal alignment.
  final TextAlign textAlign;

  /// The indent of the first line, in logical pixels before the system text
  /// size, which scales it with the text.
  final double firstLineIndent;

  /// Whether these runs belong to a heading (never auto-hyphenated).
  final bool isHeading;

  /// Pre-computed canonical UTF-16 break offsets for [runs] (supplied by
  /// `BookChapterPaginator` on split page slices so layout matches exact block
  /// breaks without recomputing). Null computes breaks from
  /// [DocumentTextStyle.hyphenator] when [textAlign] is justified.
  final List<int>? hyphenBreakOffsets;

  /// Whether to append a visual trailing `-` after the final run when a
  /// paginated slice ends mid-word at a soft hyphen (#4858).
  final bool trailingHyphen;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final base = style ?? text.body;
    final onRunTap = text.onRunTap;
    final breaks =
        hyphenBreakOffsets ??
        bookHyphenateBlockBreakOffsets(
          runs: runs,
          hyphenator: text.hyphenator,
          textAlign: textAlign,
          isHeading: isHeading,
        );
    final displayRuns = bookApplyHyphenBreaks(runs, breaks);
    final trailingStyle = trailingHyphen && runs.isNotEmpty
        ? _style(runs.last, base, tokens)
        : base;
    return Text.rich(
      TextSpan(
        style: base,
        children: [
          if (firstLineIndent > 0)
            WidgetSpan(
              child: ExcludeSemantics(child: SizedBox(width: firstLineIndent)),
            ),
          for (final item in displayRuns)
            if (item.run.isLink)
              WidgetSpan(
                alignment: item.run.noteRef
                    ? PlaceholderAlignment.top
                    : PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: DocumentLink(
                  key: ValueKey('${text.linkKeyPrefix}${item.run.linkIndex}'),
                  href: item.run.link ?? '',
                  semanticLabel: _linkLabel(item.run),
                  semanticHint: _linkHint(item.run),
                  linkUrl: _linkUrl(item.run),
                  onTap: onRunTap == null ? null : (_) => onRunTap(item.run),
                  child: Text.rich(
                    TextSpan(
                      children: _spans(
                        item.run,
                        item.displayText,
                        _linkStyle(item.run, base, tokens),
                      ),
                    ),
                    style: _linkStyle(item.run, base, tokens),
                    // The span already scales its child by the text size.
                    textScaler: TextScaler.noScaling,
                  ),
                ),
              )
            else
              ..._spans(
                item.run,
                item.displayText,
                _style(item.run, base, tokens),
              ),
          if (trailingHyphen) TextSpan(text: '-', style: trailingStyle),
        ],
      ),
      textAlign: textAlign,
    );
  }

  String? _linkLabel(QuarkDocumentRun run) {
    if (!run.noteRef) return null;
    final trimmed = run.text.trim();
    if (trimmed.isEmpty) return 'Note';
    if (trimmed.toLowerCase().startsWith('note')) return trimmed;
    return 'Note $trimmed';
  }

  String? _linkHint(QuarkDocumentRun run) {
    if (run.noteRef) return null;
    if (run.locator != null) return 'In-book link';
    final uri = _linkUrl(run);
    if (uri != null && const {'http', 'https', 'mailto'}.contains(uri.scheme)) {
      return 'External link';
    }
    return null;
  }

  Uri? _linkUrl(QuarkDocumentRun run) {
    final href = run.link;
    if (href == null || href.isEmpty) return null;
    final uri = Uri.tryParse(href);
    return uri != null && uri.hasScheme ? uri : null;
  }

  /// The run's text as spans; small capitals split into full-size capitals
  /// and smaller capitals for lower-case letters.
  List<InlineSpan> _spans(
    QuarkDocumentRun run,
    String displayText,
    TextStyle style,
  ) {
    if (!run.smallCaps) return [TextSpan(text: displayText, style: style)];
    final small = style.copyWith(
      fontSize: (style.fontSize ?? 14) * 0.8,
      letterSpacing: (style.letterSpacing ?? 0) + 0.5,
    );
    final spans = <InlineSpan>[];
    final buffer = StringBuffer();
    var lower = false;
    void flush() {
      if (buffer.isEmpty) return;
      spans.add(
        TextSpan(
          text: lower ? buffer.toString().toUpperCase() : buffer.toString(),
          style: lower ? small : style,
        ),
      );
      buffer.clear();
    }

    for (final char in displayText.characters) {
      if (char == bookHyphenationSoftHyphen) {
        buffer.write(char);
        continue;
      }
      final isLower = char != char.toUpperCase();
      if (isLower != lower) {
        flush();
        lower = isLower;
      }
      buffer.write(char);
    }
    flush();
    return spans;
  }

  TextStyle _linkStyle(
    QuarkDocumentRun run,
    TextStyle base,
    QuarkTokens tokens,
  ) => _style(run, base, tokens).copyWith(
    color: text.linkColor,
    decoration: TextDecoration.combine([
      if (!run.noteRef) TextDecoration.underline,
      if (run.strike) TextDecoration.lineThrough,
    ]),
    decorationColor: text.linkColor,
  );

  TextStyle _style(QuarkDocumentRun run, TextStyle base, QuarkTokens tokens) {
    final decorations = <TextDecoration>[
      if (run.underline) TextDecoration.underline,
      if (run.strike) TextDecoration.lineThrough,
    ];
    final raisedOrLowered = run.superscript || run.subscript || run.noteRef;
    return base.copyWith(
      fontWeight: run.bold ? FontWeight.bold : null,
      fontStyle: run.italic ? FontStyle.italic : null,
      fontFamily: run.code ? 'monospace' : null,
      backgroundColor: run.code ? tokens.card : null,
      decoration: decorations.isEmpty
          ? null
          : TextDecoration.combine(decorations),
      fontSize: raisedOrLowered && base.fontSize != null
          ? base.fontSize! * 0.75
          : null,
      fontFeatures: run.superscript
          ? const [FontFeature.enable('sups')]
          : run.subscript
          ? const [FontFeature.enable('subs')]
          : null,
    );
  }
}
