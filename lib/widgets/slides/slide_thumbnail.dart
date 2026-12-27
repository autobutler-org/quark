import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/slides/slide_editor_canvas.dart';
import 'package:quark/widgets/slides/transition/slide_transition_labels.dart';
import 'package:quark/widgets/slides/transition/slide_transition_marker.dart';
import 'package:quark_slides/quark_slides.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// One slide in the slide panel: the slide drawn by a read-only
/// [SlideCanvas] with its number, the selected one outlined, and a menu of
/// what can be done to it.
///
/// The picture takes no input and sits in its own [RepaintBoundary], so an
/// edit on the big canvas repaints only the thumbnail of the slide it
/// changed.
///
/// The menu opens from its button or a right-click on the thumbnail (#1161)
/// — or, when [compact], from a long press, since a phone's small thumbnail
/// has no room for a button big enough to hit (#4230) — and offers
/// presenting from this slide (when [onPresent] is given), duplicate, move
/// earlier, move later and delete; a move that would go nowhere and a delete
/// of the last slide are shown disabled.
///
/// A thumbnail that becomes the selected one scrolls itself into view, so a
/// slide just added or duplicated is never left off the end of the panel.
///
/// A slide that plays a transition (#1164) wears a small marker at the
/// bottom corner, and its label to a screen reader says which.
///
/// Key prefixes, each followed by the slide id: `slide_thumb_` on the
/// thumbnail, `slide_menu_` on its menu button, and `slide_present_`,
/// `slide_duplicate_`, `slide_move_earlier_`, `slide_move_later_` and
/// `slide_delete_` on the menu rows.
class SlideThumbnail extends StatefulWidget {
  /// Creates the thumbnail of [slide], the [number]th in the show.
  const SlideThumbnail({
    required this.slide,
    required this.size,
    required this.number,
    required this.selected,
    required this.onSelect,
    required this.onDuplicate,
    this.imageBuilder,
    this.onDelete,
    this.onMoveEarlier,
    this.onMoveLater,
    this.onPresent,
    this.theme,
    this.transition = SlideTransitionSpec.none,
    this.compact = false,
    super.key,
  });

  /// Whether the thumbnail is a phone strip's: no menu button, and a long
  /// press opens the menu.
  final bool compact;

  /// The presentation's theme, which the slide is drawn in; null for none.
  final SlideTheme? theme;

  /// The transition the slide plays, which a marker shows unless it is
  /// none (#1164).
  final SlideTransitionSpec transition;

  /// The slide to draw.
  final Slide slide;

  /// The presentation's slide size.
  final SlideSize size;

  /// The slide's position in the show, counting from 1.
  final int number;

  /// Whether this is the slide on the canvas.
  final bool selected;

  /// Called when the thumbnail is tapped.
  final VoidCallback onSelect;

  /// Called from the menu's Duplicate row.
  final VoidCallback? onDuplicate;

  /// Draws image elements and background images.
  final SlideImageBuilder? imageBuilder;

  /// Called from the menu's Delete row; null disables it.
  final VoidCallback? onDelete;

  /// Called from the menu's Move earlier row; null disables it.
  final VoidCallback? onMoveEarlier;

  /// Called from the menu's Move later row; null disables it.
  final VoidCallback? onMoveLater;

  /// Called from the menu's Present from this slide row; null leaves the
  /// row out.
  final VoidCallback? onPresent;

  @override
  State<SlideThumbnail> createState() => _SlideThumbnailState();
}

class _SlideThumbnailState extends State<SlideThumbnail> {
  @override
  void didUpdateWidget(SlideThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _reveal();
  }

  @override
  void initState() {
    super.initState();
    // A new slide is built already selected.
    if (widget.selected) _reveal();
  }

  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      // No glide under reduced motion: Android's and the browser's flag,
      // and iOS Reduce Motion, which does not set the first.
      duration:
          MediaQuery.disableAnimationsOf(context) ||
              WidgetsBinding
                  .instance
                  .platformDispatcher
                  .accessibilityFeatures
                  .reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 200),
    );
  });

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final SlideThumbnail(
      :slide,
      :size,
      :number,
      :selected,
      :onSelect,
      :onDuplicate,
      :imageBuilder,
      :onDelete,
      :onMoveEarlier,
      :onMoveLater,
      :onPresent,
      :transition,
      :compact,
    ) = widget;
    final id = slide.id;
    final entries = [
      if (onPresent != null) ...[
        QuarkMenuEntry(
          key: ValueKey('slide_present_$id'),
          label: 'Present from this slide',
          onSelected: onPresent,
        ),
        const QuarkMenuEntry.divider(),
      ],
      QuarkMenuEntry(
        key: ValueKey('slide_duplicate_$id'),
        label: 'Duplicate',
        onSelected: onDuplicate,
      ),
      QuarkMenuEntry(
        key: ValueKey('slide_move_earlier_$id'),
        label: 'Move earlier',
        onSelected: onMoveEarlier,
      ),
      QuarkMenuEntry(
        key: ValueKey('slide_move_later_$id'),
        label: 'Move later',
        onSelected: onMoveLater,
      ),
      const QuarkMenuEntry.divider(),
      QuarkMenuEntry(
        key: ValueKey('slide_delete_$id'),
        label: 'Delete',
        destructive: true,
        onSelected: onDelete,
      ),
    ];
    void openMenu() {
      final box = context.findRenderObject()! as RenderBox;
      showQuarkMenu(
        context,
        position: box.localToGlobal(box.size.center(Offset.zero)),
        entries: entries,
      );
    }

    return GestureDetector(
      // The menu button, or the long press action, is the screen reader's
      // way to the same rows.
      excludeFromSemantics: true,
      onSecondaryTapUp: (details) => showQuarkMenu(
        context,
        position: details.globalPosition,
        entries: entries,
      ),
      onLongPress: compact ? openMenu : null,
      child: Stack(
        children: [
          Semantics(
            container: true,
            button: true,
            selected: selected,
            label: transition.kind == SlideTransitionKind.none
                ? 'Slide $number'
                : 'Slide $number, ${SlideTransitionLabels.describe(transition)}',
            onTap: onSelect,
            onLongPress: compact ? openMenu : null,
            onLongPressHint: compact ? 'Slide $number options' : null,
            excludeSemantics: true,
            child: InkWell(
              mouseCursor: WidgetStateMouseCursor.clickable,
              key: ValueKey('slide_thumb_$id'),
              onTap: onSelect,
              borderRadius: BorderRadius.circular(tokens.radiusSm),
              child: Container(
                padding: EdgeInsets.all(tokens.spacingXs),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(tokens.radiusSm),
                  border: Border.all(
                    color: selected ? tokens.primary : tokens.border,
                    width: selected ? 3 : 1,
                  ),
                ),
                child: Stack(
                  children: [
                    RepaintBoundary(
                      child: SlideCanvas.readOnly(
                        slide: slide,
                        size: size,
                        theme: widget.theme,
                        imageBuilder: imageBuilder,
                        style: SlideEditorCanvas.styleOf(context),
                      ),
                    ),
                    PositionedDirectional(
                      end: tokens.spacingXs,
                      bottom: tokens.spacingXs,
                      child: SlideTransitionMarker(transition: transition),
                    ),
                    PositionedDirectional(
                      start: tokens.spacingXs,
                      bottom: tokens.spacingXs,
                      child: Container(
                        padding: EdgeInsets.symmetric(
                          horizontal: tokens.spacingXs,
                        ),
                        decoration: BoxDecoration(
                          color: selected ? tokens.primary : tokens.card,
                          borderRadius: BorderRadius.circular(tokens.radiusSm),
                        ),
                        child: Text(
                          '$number',
                          textScaler: TextScaler.noScaling,
                          style: TextStyle(
                            fontSize: 12,
                            color: selected
                                ? tokens.primaryForeground
                                : tokens.foreground,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (!compact)
            PositionedDirectional(
              top: 0,
              end: 0,
              // A backdrop of its own, so the glyph reads on any slide color.
              child: Material(
                color: tokens.card.withValues(alpha: 0.85),
                shape: const CircleBorder(),
                child: QuarkMenuButton(
                  key: ValueKey('slide_menu_$id'),
                  tooltip: 'Slide $number options',
                  entries: entries,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
