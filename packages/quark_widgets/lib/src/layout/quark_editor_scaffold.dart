import 'package:material_ui/material_ui.dart';

import '../theme/quark_tokens.dart';
import 'quark_app_bar.dart';

/// The page around a document editor, a drill-down page with a back arrow
/// in place of the brand button: a bar with the document's [title] and the
/// page's actions, over the editor's [body].
///
/// At [QuarkAppBar.compactBreakpoint] and wider the bar shows [actions] and
/// the optional [bottom] row. Narrower — a phone — it shows
/// [compactActions] instead, at most [QuarkAppBar.compactMaxActions] of
/// them, puts the [subtitle] under the title, and leaves [bottom] out, so
/// the document keeps the height: the bar is one row and the body starts
/// right under it.
///
/// [onBack] puts a back arrow first; null leaves the leading slot to the
/// navigator, which shows its own back arrow when there is a page to pop
/// to.
///
/// Key prefixes: `editor_bar_title` on the title and `editor_bar_subtitle`
/// on the subtitle.
///
/// ```dart
/// QuarkEditorScaffold(
///   title: 'Quarterly review',
///   subtitle: 'Slide 1 of 4 · Saved',
///   onBack: leave,
///   actions: [undo, redo, saveChip, exportButton, presentChip],
///   compactActions: [presentChip, moreMenu],
///   bottom: zoomRow,
///   body: editor,
/// );
/// ```
class QuarkEditorScaffold extends StatelessWidget {
  /// Creates the page editing a document called [title] in [body].
  const QuarkEditorScaffold({
    required this.title,
    required this.body,
    this.subtitle,
    this.onBack,
    this.actions = const [],
    this.compactActions = const [],
    this.bottom,
    super.key,
  });

  /// The document's name.
  final String title;

  /// The editor, under the bar.
  final Widget body;

  /// A line under the title on a phone, such as where the reader is and
  /// whether the document is saved; null for none. A wide bar leaves it
  /// out: its [bottom] row has the room to say the same.
  final String? subtitle;

  /// Leaves the editor from the back arrow; null leaves the slot to the
  /// navigator.
  final VoidCallback? onBack;

  /// The trailing controls at [QuarkAppBar.compactBreakpoint] and wider.
  final List<Widget> actions;

  /// The trailing controls on a phone, at most
  /// [QuarkAppBar.compactMaxActions] of them; the rest belong in a menu.
  final List<Widget> compactActions;

  /// A second row on a wide window; a phone leaves it out.
  final PreferredSizeWidget? bottom;

  @override
  Widget build(BuildContext context) {
    final compact = QuarkAppBar.isCompact(context);
    assert(
      compactActions.length <= QuarkAppBar.compactMaxActions,
      'A phone bar holds at most ${QuarkAppBar.compactMaxActions} actions.',
    );
    final tokens = QuarkTokens.of(context);
    final text = Theme.of(context).textTheme;
    final subtitle = this.subtitle;
    final onBack = this.onBack;
    final titleText = Text(
      title,
      key: const ValueKey('editor_bar_title'),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return Scaffold(
      body: body,
      appBar: AppBar(
        leading: onBack == null ? null : BackButton(onPressed: onBack),
        title: compact && subtitle != null
            ? Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DefaultTextStyle.merge(
                    style: text.titleMedium,
                    child: titleText,
                  ),
                  Text(
                    subtitle,
                    key: const ValueKey('editor_bar_subtitle'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text.bodySmall?.copyWith(
                      color: tokens.mutedForeground,
                    ),
                  ),
                ],
              )
            : titleText,
        actions: [
          Row(
            mainAxisSize: MainAxisSize.min,
            spacing: tokens.spacingSm,
            children: compact ? compactActions : actions,
          ),
        ],
        bottom: compact ? null : bottom,
      ),
    );
  }
}
