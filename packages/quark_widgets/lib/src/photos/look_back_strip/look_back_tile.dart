import 'package:material_ui/material_ui.dart';
import 'package:quark_icons/quark_icons.dart';

import '../../models/photo_item.dart';
import '../../theme/quark_tokens.dart';

/// One photo of a `LookBackStrip`: its square thumbnail, which opens it, and
/// a close button in the corner that dismisses it.
class LookBackTile extends StatelessWidget {
  /// Creates the tile for [photo].
  const LookBackTile({
    required this.photo,
    required this.size,
    required this.thumbnail,
    required this.onOpen,
    this.onDismiss,
    super.key,
  });

  /// The photo drawn.
  final PhotoItem photo;

  /// The side of the square.
  final double size;

  /// The photo's thumbnail, filling the square.
  final Widget thumbnail;

  /// Opens the photo.
  final VoidCallback onOpen;

  /// Dismisses the photo; null leaves the close button off.
  final VoidCallback? onDismiss;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final dismiss = onDismiss;
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(tokens.radiusMd),
            child: Material(
              color: tokens.card,
              child: InkWell(
                mouseCursor: WidgetStateMouseCursor.clickable,
                key: ValueKey('look_back_photo_${photo.id}'),
                onTap: onOpen,
                child: Semantics(
                  label: photo.name,
                  button: true,
                  child: thumbnail,
                ),
              ),
            ),
          ),
          if (dismiss != null)
            // A 48 x 48 target in the corner, the size a finger needs,
            // around a small circle that keeps the photo visible.
            Positioned(
              top: 0,
              right: 0,
              child: Tooltip(
                message: 'Hide from Looking back',
                child: InkResponse(
                  mouseCursor: WidgetStateMouseCursor.clickable,
                  key: ValueKey('look_back_dismiss_${photo.id}'),
                  onTap: dismiss,
                  radius: 24,
                  child: SizedBox.square(
                    dimension: 48,
                    child: Align(
                      alignment: Alignment.topRight,
                      child: Padding(
                        padding: EdgeInsets.all(tokens.spacingXs),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: tokens.background.withValues(alpha: 0.8),
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(tokens.spacingXs),
                            child: Icon(
                              QuarkIcons.close,
                              size: 14,
                              color: tokens.foreground,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
