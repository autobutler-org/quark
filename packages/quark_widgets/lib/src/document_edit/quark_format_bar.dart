import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../layout/quark_bar_icon_button.dart';
import '../layout/quark_toolbar_scroller.dart';
import '../theme/quark_tokens.dart';

/// The short formatting bar a phone shows over its on-screen keyboard while a
/// document is being edited: undo, bold, italic, heading, list, redo, and an
/// optional Done.
///
/// A phone has no room for a full toolbar above the page, and formatting used
/// to need the overflow menu there (#4228). This bar holds the few actions
/// people reach for while typing, each a [QuarkBarIconButton] with a 48dp
/// touch target, and lifts itself by `MediaQuery.viewInsetsOf(context)` so a
/// keyboard never covers it. Inside a `Scaffold` that already resizes for
/// the keyboard that inset is zero, so it is never lifted twice. With no
/// keyboard up it keeps clear of the bottom safe area instead.
///
/// A null callback disables its button (undo with nothing to undo). The
/// `bold`, `italic`, `heading` and `list` flags show which styles the caret
/// sits in, and are announced as on or off.
///
/// Key prefixes: `format_bar_undo`, `format_bar_bold`, `format_bar_italic`,
/// `format_bar_heading`, `format_bar_list`, `format_bar_redo`, and
/// `format_bar_done`.
///
/// ```dart
/// QuarkFormatBar(
///   onUndo: controller.hasUndo ? controller.undo : null,
///   onRedo: controller.hasRedo ? controller.redo : null,
///   bold: isBold,
///   onBold: toggleBold,
///   italic: isItalic,
///   onItalic: toggleItalic,
///   heading: isHeading,
///   onHeading: toggleHeading,
///   list: isList,
///   onList: toggleList,
///   onDone: stopEditing,
/// );
/// ```
class QuarkFormatBar extends StatelessWidget {
  /// Creates a format bar.
  const QuarkFormatBar({
    required this.onUndo,
    required this.onRedo,
    required this.onBold,
    required this.onItalic,
    required this.onHeading,
    required this.onList,
    this.bold = false,
    this.italic = false,
    this.heading = false,
    this.list = false,
    this.onDone,
    super.key,
  });

  /// Undoes the last edit. Null disables it.
  final VoidCallback? onUndo;

  /// Redoes the last undone edit. Null disables it.
  final VoidCallback? onRedo;

  /// Toggles bold on the selection.
  final VoidCallback? onBold;

  /// Toggles italic on the selection.
  final VoidCallback? onItalic;

  /// Toggles a heading on the current line.
  final VoidCallback? onHeading;

  /// Toggles a bulleted list on the current line.
  final VoidCallback? onList;

  /// Whether the selection is bold.
  final bool bold;

  /// Whether the selection is italic.
  final bool italic;

  /// Whether the current line is a heading.
  final bool heading;

  /// Whether the current line is in a bulleted list.
  final bool list;

  /// Stops editing. Null leaves the Done button out.
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final onDone = this.onDone;
    final lift =
        MediaQuery.viewInsetsOf(context).bottom +
        MediaQuery.paddingOf(context).bottom;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: tokens.card,
        border: Border(top: BorderSide(color: tokens.border)),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          tokens.spacingSm,
          tokens.spacingXs,
          tokens.spacingSm,
          tokens.spacingXs + lift,
        ),
        // Seven 48dp targets fit a 360dp phone; anything narrower scrolls
        // sideways rather than overflowing.
        child: Center(
          child: QuarkToolbarScroller(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                QuarkBarIconButton(
                  key: const ValueKey('format_bar_undo'),
                  icon: QuarkIcons.undo,
                  tooltip: 'Undo',
                  onPressed: onUndo,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('format_bar_bold'),
                  icon: QuarkIcons.format_bold,
                  tooltip: 'Bold',
                  selected: bold,
                  onPressed: onBold,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('format_bar_italic'),
                  icon: QuarkIcons.format_italic,
                  tooltip: 'Italic',
                  selected: italic,
                  onPressed: onItalic,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('format_bar_heading'),
                  icon: QuarkIcons.format_heading,
                  tooltip: 'Heading',
                  selected: heading,
                  onPressed: onHeading,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('format_bar_list'),
                  icon: QuarkIcons.format_list_bulleted,
                  tooltip: 'Bulleted list',
                  selected: list,
                  onPressed: onList,
                ),
                QuarkBarIconButton(
                  key: const ValueKey('format_bar_redo'),
                  icon: QuarkIcons.redo,
                  tooltip: 'Redo',
                  onPressed: onRedo,
                ),
                if (onDone != null)
                  QuarkBarIconButton(
                    key: const ValueKey('format_bar_done'),
                    icon: QuarkIcons.check,
                    tooltip: 'Done editing',
                    onPressed: onDone,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
