import 'package:material_ui/material_ui.dart';
import 'package:quark/models/montage_photo.dart';
import 'package:quark_icons/quark_icons.dart';
import 'package:quark_widgets/quark_widgets.dart';

/// A photo in the collage or animated GIF editor (#4190): its preview turned
/// by the user's rotation, so it is the shape the library shows, or a blank
/// square while it loads or when it has none.
class MontagePhotoImage extends StatelessWidget {
  /// Creates the image of [preview].
  const MontagePhotoImage({
    required this.preview,
    this.fit = BoxFit.fill,
    super.key,
  });

  /// The preview, or null while it loads or when it cannot.
  final MontagePreview? preview;

  /// How the preview fills the space it is given.
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final preview = this.preview;
    if (preview == null) {
      final tokens = QuarkTokens.of(context);
      return SizedBox.square(
        dimension: 96,
        child: ColoredBox(
          color: tokens.input,
          child: Icon(QuarkIcons.image_outlined, color: tokens.mutedForeground),
        ),
      );
    }
    return RotatedBox(
      quarterTurns: preview.rotationQuarters,
      child: Image.memory(preview.bytes, fit: fit, gaplessPlayback: true),
    );
  }
}
