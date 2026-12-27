import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/utils/image_viewer_config.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark_widgets/quark_widgets.dart' show reduceMotionOf;

/// One of the photo viewer's bars, which a tap on the photo hides and shows
/// and a swipe down fades out (#5723).
///
/// The bar keeps its place while hidden, so the photo between the bars never
/// moves or changes size.
class ViewerChrome extends StatelessWidget implements PreferredSizeWidget {
  /// Whether a tap has hidden the bars.
  final bool hidden;

  /// How far the photo has been pulled.
  final ValueListenable<PhotoPull> pull;

  /// The bar's height as an app bar; unused for a bottom bar.
  final double height;

  /// The bar.
  final Widget child;

  /// Creates a bar that fades with [hidden] and [pull].
  const ViewerChrome({
    super.key,
    required this.hidden,
    required this.pull,
    this.height = kToolbarHeight,
    required this.child,
  });

  @override
  Size get preferredSize => Size.fromHeight(height);

  @override
  Widget build(BuildContext context) => IgnorePointer(
    ignoring: hidden,
    child: AnimatedOpacity(
      opacity: hidden ? 0 : 1,
      duration: reduceMotionOf(context)
          ? Duration.zero
          : ImageViewerConfig.chromeFadeDuration,
      child: ValueListenableBuilder<PhotoPull>(
        valueListenable: pull,
        builder: (_, pull, child) => Opacity(
          opacity: (1 - pull.down) * (1 - pull.leaving),
          child: child,
        ),
        child: child,
      ),
    ),
  );
}
