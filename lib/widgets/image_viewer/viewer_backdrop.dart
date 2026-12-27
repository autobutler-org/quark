import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/photo_pull.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// The black behind the photo viewer, fading as the photo is pulled down
/// (#5723).
///
/// The page under an opaque route is not painted, so there is nothing to see
/// through to while the finger is down: the black fades to the app's own page
/// color instead. Once the viewer is closing the page under it is painted
/// again, and the backdrop clears to show it.
///
/// Only this repaints as [pull] changes; nothing over it is rebuilt.
class ViewerBackdrop extends StatelessWidget {
  /// How far the photo has been pulled.
  final ValueListenable<PhotoPull> pull;

  /// Creates the backdrop, following [pull].
  const ViewerBackdrop({super.key, required this.pull});

  @override
  Widget build(BuildContext context) {
    final page = QuarkTokens.of(context).background;
    return ValueListenableBuilder<PhotoPull>(
      valueListenable: pull,
      builder: (_, pull, _) => ColoredBox(
        color: Color.lerp(
          Colors.black,
          page,
          pull.down,
        )!.withValues(alpha: 1 - pull.leaving),
      ),
    );
  }
}
