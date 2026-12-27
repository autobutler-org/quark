import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';

/// An app bar title with a one-word state under it: "Saved", "Saving",
/// "Read-only".
///
/// An editor's mode and save state used to live in a strip of small labels
/// under the page, far from where a person looks for them (#4228). This puts
/// the state right under the name. On a narrow bar the title trails off
/// in an ellipsis rather than pushing the actions off the edge.
///
/// [onTap] makes the whole title tappable — renaming a document, say — and
/// [tooltip] says what the tap does. A null [onTap] leaves it plain text.
///
/// Key prefixes: `bar_title_status` on the status line. The title itself takes
/// the caller's `key`, which is what a test or `.probe` script taps.
///
/// ```dart
/// QuarkBarTitle(
///   key: const ValueKey('doc_rename_title'),
///   title: 'Shopping list',
///   status: 'Saved',
///   tooltip: 'Rename',
///   onTap: rename,
/// );
/// ```
class QuarkBarTitle extends StatelessWidget {
  /// Creates a title reading [title] over [status].
  const QuarkBarTitle({
    required this.title,
    this.status,
    this.tooltip,
    this.onTap,
    super.key,
  });

  /// The page's name.
  final String title;

  /// The one-word state under the name. Null leaves the title on its own.
  final String? status;

  /// What a tap on the title does, shown on hover and read by screen readers.
  final String? tooltip;

  /// Called when the title is tapped. Null makes it plain text.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final status = this.status;
    final tooltip = this.tooltip;
    Widget label = Column(
      mainAxisSize: MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        if (status != null)
          Text(
            status,
            key: const ValueKey('bar_title_status'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w400,
              color: tokens.mutedForeground,
            ),
          ),
      ],
    );
    if (onTap != null) {
      // A 48dp target at least, however short the name (#2605).
      label = InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: onTap,
        borderRadius: BorderRadius.circular(tokens.radiusSm),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kMinInteractiveDimension,
            minHeight: kMinInteractiveDimension,
          ),
          child: label,
        ),
      );
    }
    return tooltip == null ? label : Tooltip(message: tooltip, child: label);
  }
}
