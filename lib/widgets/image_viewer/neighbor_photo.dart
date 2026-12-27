import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:quark/widgets/image_viewer/current_photo.dart';

/// The photo beside the one on screen, shown while a swipe drags it in
/// (#5723).
///
/// Only the picture: no zoom, no gestures. It is laid out and decoded exactly
/// as [CurrentPhoto] will, so nothing moves or blinks when the swipe lands and
/// that takes over.
class NeighborPhoto extends StatelessWidget {
  /// The photo's bytes.
  final Uint8List bytes;

  /// Creates the picture of [bytes].
  const NeighborPhoto({super.key, required this.bytes});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => Center(
      child: Image(
        image: CurrentPhoto.still(context, bytes, constraints.biggest),
        fit: BoxFit.contain,
        gaplessPlayback: true,
        // A photo nothing decodes says so once it is the one on screen.
        errorBuilder: (_, _, _) => const SizedBox.shrink(),
      ),
    ),
  );
}
