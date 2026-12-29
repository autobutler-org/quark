import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

/// The selection circle in a `PhotoGridTile`'s top left corner.
///
/// Fills the tile, so it can appear while the mouse is anywhere over it, but
/// only the circle takes the pointer. While photos are being selected it is
/// always there and only shows whether this one is; the tile takes its taps.
/// Before that, with [onSelect], it appears under the mouse and a click on it
/// starts the selection.
///
/// Key prefix: `photo_tile_check_<id>`.
class PhotoTileCheck extends StatefulWidget {
  /// Creates the circle for the photo [id].
  const PhotoTileCheck({
    required this.id,
    required this.isSelected,
    required this.selectionMode,
    this.onSelect,
    this.onPointerDown,
    super.key,
  });

  /// The photo's id, for the key.
  final String id;

  /// Whether the photo is selected. Fills the circle, in [selectionMode].
  final bool isSelected;

  /// Whether photos are being selected.
  final bool selectionMode;

  /// Called when the circle is clicked outside [selectionMode]. Null shows no
  /// circle there.
  final VoidCallback? onSelect;

  /// Called with each pointer that goes down on the circle, so a drag from it
  /// can select.
  final ValueChanged<PointerDownEvent>? onPointerDown;

  /// How wide the circle is.
  static const double size = 22;

  /// How wide the square around the circle that takes the pointer is.
  static const double target = 36;

  @override
  State<PhotoTileCheck> createState() => _PhotoTileCheckState();
}

class _PhotoTileCheckState extends State<PhotoTileCheck> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final PhotoTileCheck(:onSelect, :selectionMode) = widget;
    final isSelected = selectionMode && widget.isSelected;
    final circle = !selectionMode && (onSelect == null || !_hovered)
        ? null
        : Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: widget.onPointerDown,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              // The tile's own semantics say whether it is selected, and a
              // screen reader has Select in the bar.
              excludeFromSemantics: true,
              onTap: selectionMode ? null : onSelect,
              child: SizedBox.square(
                dimension: PhotoTileCheck.target,
                child: Center(
                  child: AnimatedContainer(
                    key: ValueKey('photo_tile_check_${widget.id}'),
                    duration: const Duration(milliseconds: 150),
                    width: PhotoTileCheck.size,
                    height: PhotoTileCheck.size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: isSelected
                          ? colorScheme.primary
                          // Legible on a bright photo, which has no dim over
                          // it before selecting.
                          : selectionMode
                          ? Colors.transparent
                          : Colors.black38,
                      border: Border.all(
                        color: isSelected
                            ? colorScheme.primary
                            : Colors.white.withValues(alpha: 0.8),
                        width: 2,
                      ),
                    ),
                    child: isSelected
                        ? Icon(
                            QuarkIcons.check,
                            size: 14,
                            color: colorScheme.onPrimary,
                          )
                        : null,
                  ),
                ),
              ),
            ),
          );
    return MouseRegion(
      opaque: false,
      hitTestBehavior: HitTestBehavior.translucent,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Align(alignment: Alignment.topLeft, child: circle),
    );
  }
}
