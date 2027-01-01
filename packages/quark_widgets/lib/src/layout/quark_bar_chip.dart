import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_theme.dart';
import '../theme/quark_tokens.dart';
import 'quark_bar_icon_button.dart';

/// A labeled top bar action: a glyph and a word, in the same bordered, filled
/// shape as a [QuarkBarIconButton] and at the same height.
///
/// Create actions are chips rather than a bare `+`, because "Upload",
/// "New folder" and "New file" are three different things and a lone plus
/// cannot say which one it is (#2311). A chip is also the shape for a toggle
/// the user should be able to read the state of: [active] tints it with the
/// primary color.
///
/// Like the icon button, the visual is [QuarkBarIconButton.size] tall inside a
/// [QuarkBarIconButton.tapTargetSize] touch target, growing taller only when
/// a large text size makes the label need it (#2606), with
/// [QuarkBarIconButton.tapTargetMargin] of space on either side, so chips and
/// icon buttons sit the same distance apart in a bar (#2605).
///
/// A null [onPressed] renders it disabled. [isBusy] swaps the glyph for a
/// spinner and refuses taps, for an action that is already running.
///
/// Narrower than [compactBreakpoint] — phones and narrow landscape or inner
/// foldable viewports where the wide bar's refresh and app-wide controls
/// leave no room for words — a chip gives its label up to its tooltip and
/// renders as a [QuarkBarIconButton], so a bar with a create action still
/// fits without dropping it. The [active] tint does not survive that; a
/// toggle whose state matters on a narrow bar belongs in a menu. [keepLabel]
/// opts out, for the one chip whose word is the point, such as the label on
/// a collapsed menu.
///
/// Key prefixes: none of its own. Every bar action passes its own `key`.
///
/// ```dart
/// QuarkBarChip(
///   key: const ValueKey('docs_new'),
///   icon: QuarkIcons.add,
///   label: 'New document',
///   onPressed: createDocument,
/// );
/// ```
class QuarkBarChip extends StatelessWidget {
  /// Creates a chip reading [label] beside [icon].
  const QuarkBarChip({
    required this.icon,
    required this.label,
    required this.onPressed,
    this.onLongPress,
    this.active = false,
    this.tooltip,
    this.keepLabel = false,
    this.iconColor,
    this.isBusy = false,
    super.key,
  });

  /// The viewport width below which a chip renders icon-only.
  ///
  /// Wider than `QuarkAppBar.compactBreakpoint` (`600`), where the refresh
  /// slot and app-wide controls join the bar and leave narrow wide-bars
  /// (`669–678pt`) room for glyphs rather than words (#6046).
  static const double compactBreakpoint = 760;

  /// Whether a chip in [context] drops its label, below [compactBreakpoint].
  static bool isCompact(BuildContext context) =>
      MediaQuery.sizeOf(context).width < compactBreakpoint;

  /// The glyph, from `QuarkIcons`.
  final IconData icon;

  /// The word on the chip.
  final String label;

  /// Runs the action. Null renders the chip disabled.
  final VoidCallback? onPressed;

  /// Runs a second action on a long press, such as a choice the plain tap
  /// skips. Null leaves a long press to the tooltip.
  final VoidCallback? onLongPress;

  /// Whether the chip is a toggle that is currently on.
  final bool active;

  /// What the chip does, for a [label] that names a mode without explaining
  /// it (#2037). Null shows no tooltip: the label already says it.
  final String? tooltip;

  /// Whether the label stays on a phone. False drops it into the tooltip
  /// below [compactBreakpoint].
  final bool keepLabel;

  /// The glyph's own color, for a chip that doubles as a legend, such as the
  /// calendar filter's (#4838). Null draws it in the label's color. The
  /// label keeps its own color either way, so the chip still reads by word.
  final Color? iconColor;

  /// Whether the action is already running. True shows a spinner in place of
  /// [icon] and blocks further taps.
  final bool isBusy;

  @override
  Widget build(BuildContext context) {
    if (!keepLabel && isCompact(context)) {
      return QuarkBarIconButton(
        icon: icon,
        tooltip: tooltip ?? label,
        onPressed: onPressed,
        onLongPress: onLongPress,
        isBusy: isBusy,
      );
    }
    final tokens = QuarkTokens.of(context);
    final foreground = active ? tokens.primary : tokens.secondaryForeground;
    final chip = OutlinedButton.icon(
      onPressed: isBusy ? null : onPressed,
      onLongPress: isBusy ? null : onLongPress,
      icon: isBusy
          ? const QuarkLoader(size: QuarkBarIconButton.glyphSize)
          : Icon(icon),
      label: Text(label),
      style:
          OutlinedButton.styleFrom(
            foregroundColor: foreground,
            iconColor: iconColor ?? foreground,
            disabledForegroundColor: tokens.mutedForeground,
            disabledIconColor: tokens.mutedForeground,
            backgroundColor: active
                ? tokens.primary.withValues(alpha: 0.12)
                : tokens.input,
            disabledBackgroundColor: tokens.input,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(tokens.radiusLg),
            ),
            iconSize: QuarkBarIconButton.glyphSize,
            textStyle: Theme.of(context).textTheme.labelLarge,
            padding: EdgeInsets.symmetric(
              horizontal: tokens.spacingSm + tokens.spacingXs,
            ),
            // No maximum: at large text sizes the label is taller than a bar
            // button, and the chip grows to hold it rather than clip it (#2606).
            minimumSize: const Size(0, QuarkBarIconButton.size),
            tapTargetSize: MaterialTapTargetSize.padded,
            visualDensity: VisualDensity.standard,
            // Through the theme's focus outline: a side of its own would replace
            // it, and on the input fill a focused button looked like any other
            // (#2604).
          ).copyWith(
            side: QuarkTheme.focusRing(
              tokens,
              resting: active
                  ? tokens.primary.withValues(alpha: 0.3)
                  : tokens.border,
            ),
          ),
    );
    final message = tooltip;
    // The tooltip sits inside the MergeSemantics so its text joins the button's
    // node; above it, the tooltip's semantics have no node of their own and
    // land on whatever ancestor has one, which can be the page (#3645).
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: QuarkBarIconButton.tapTargetMargin,
      ),
      child: message == null
          ? chip
          : MergeSemantics(
              child: Tooltip(message: message, child: chip),
            ),
    );
  }
}
