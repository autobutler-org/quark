import 'package:material_ui/material_ui.dart';

/// A link in a `QuarkDocumentView` that reports its target to the caller.
class DocumentLink extends StatelessWidget {
  /// Creates a link showing [child].
  const DocumentLink({
    required this.href,
    required this.child,
    this.onTap,
    this.semanticLabel,
    this.semanticHint,
    this.linkUrl,
    super.key,
  });

  /// The target exactly as the source document wrote it.
  final String href;

  /// The styled link text.
  final Widget child;

  /// Called with [href] when tapped; null leaves the link inert.
  final ValueChanged<String>? onTap;

  /// Spoken label replacing [child]'s text, such as "Note 1" for a bare
  /// footnote marker; null reads [child]'s text directly.
  final String? semanticLabel;

  /// Extra spoken context for the kind of link, such as "External link" or
  /// "In-book link".
  final String? semanticHint;

  /// Parsed destination URI for web links, surfaced to platform accessibility
  /// trees when available.
  final Uri? linkUrl;

  @override
  Widget build(BuildContext context) {
    final onTap = this.onTap;
    if (onTap == null) return child;
    final tappable = MouseRegion(
      cursor: SystemMouseCursors.click,
      // Selectable text shows its own cursor, and takes this one instead.
      child: DefaultSelectionStyle.merge(
        mouseCursor: SystemMouseCursors.click,
        child: GestureDetector(onTap: () => onTap(href), child: child),
      ),
    );
    if (semanticLabel != null) {
      return Semantics(
        container: true,
        link: true,
        linkUrl: linkUrl,
        label: semanticLabel,
        hint: semanticHint,
        excludeSemantics: true,
        onTap: () => onTap(href),
        child: tappable,
      );
    }
    return MergeSemantics(
      child: Semantics(
        link: true,
        linkUrl: linkUrl,
        hint: semanticHint,
        child: tappable,
      ),
    );
  }
}
