import 'package:material_ui/material_ui.dart';

import '../../theme/quark_tokens.dart';

/// One slide thumbnail in a presentation viewer's side strip: its 1-based
/// [number], the preview [child] drawn at [aspectRatio], and a primary border
/// while [selected].
///
/// When a tile becomes selected it scrolls itself into view, jumping without
/// animation under reduced motion.
class PresentationThumbnailTile extends StatefulWidget {
  /// Creates a thumbnail tile for the [number]th slide.
  const PresentationThumbnailTile({
    required this.number,
    required this.aspectRatio,
    required this.selected,
    required this.onTap,
    required this.child,
    super.key,
  });

  /// The slide's 1-based number.
  final int number;

  /// Width divided by height of the slide.
  final double aspectRatio;

  /// Whether this is the slide currently shown on the stage.
  final bool selected;

  /// Called when the tile is tapped.
  final VoidCallback? onTap;

  /// The rendered thumbnail of the slide.
  final Widget child;

  @override
  State<PresentationThumbnailTile> createState() =>
      _PresentationThumbnailTileState();
}

class _PresentationThumbnailTileState extends State<PresentationThumbnailTile> {
  @override
  void initState() {
    super.initState();
    if (widget.selected) _reveal();
  }

  @override
  void didUpdateWidget(PresentationThumbnailTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selected && !oldWidget.selected) _reveal();
  }

  void _reveal() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted) return;
    final reduced =
        MediaQuery.disableAnimationsOf(context) ||
        WidgetsBinding
            .instance
            .platformDispatcher
            .accessibilityFeatures
            .reduceMotion;
    Scrollable.ensureVisible(
      context,
      alignment: 0.5,
      duration: reduced ? Duration.zero : const Duration(milliseconds: 200),
    );
  });

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final selected = widget.selected;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Slide ${widget.number}',
      onTap: widget.onTap,
      excludeSemantics: true,
      child: InkWell(
        mouseCursor: WidgetStateMouseCursor.clickable,
        onTap: widget.onTap,
        borderRadius: BorderRadius.circular(tokens.radiusMd),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: tokens.spacingSm,
            vertical: tokens.spacingXs,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: tokens.spacingSm,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 24),
                child: Text(
                  '${widget.number}',
                  textAlign: TextAlign.end,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: selected ? tokens.primary : tokens.mutedForeground,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
              Expanded(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                    border: Border.all(
                      color: selected ? tokens.primary : tokens.border,
                      width: selected ? 2 : 1,
                    ),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(tokens.radiusSm),
                    child: AspectRatio(
                      aspectRatio: widget.aspectRatio,
                      child: RepaintBoundary(
                        child: IgnorePointer(child: widget.child),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
