import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A Live Photo's key photo, drawn over the camera's still in the viewer
/// (#4159): the frame of its motion someone chose to show instead.
///
/// The caller gives it the still's own box, and the frame covers that box.
/// A new [image] cross-fades over the old one in
/// [ImageViewerConfig.keyPhotoFadeDuration], and null fades back to the
/// still; under reduced motion both are instant. Until the frame loads, the
/// still shows through. It takes no pointer events.
class KeyPhotoLayer extends StatelessWidget {
  /// The key photo, or null to show the camera's still.
  final ImageProvider? image;

  const KeyPhotoLayer({super.key, required this.image});

  @override
  Widget build(BuildContext context) {
    final image = this.image;
    final fade = reduceMotionOf(context)
        ? Duration.zero
        : ImageViewerConfig.keyPhotoFadeDuration;
    return IgnorePointer(
      child: AnimatedSwitcher(
        duration: fade,
        layoutBuilder: (current, previous) =>
            Stack(fit: StackFit.expand, children: [...previous, ?current]),
        child: image == null
            ? const SizedBox.expand(key: ValueKey('key_photo_none'))
            : Image(
                key: ValueKey(image),
                image: image,
                fit: BoxFit.cover,
                // A frame not loaded yet shows the still under it, and one
                // that lands fades in rather than popping.
                frameBuilder: (context, child, frame, sync) => sync
                    ? child
                    : AnimatedOpacity(
                        opacity: frame == null ? 0 : 1,
                        duration: fade,
                        child: child,
                      ),
                errorBuilder: (context, error, stack) =>
                    const SizedBox.shrink(),
              ),
      ),
    );
  }
}
