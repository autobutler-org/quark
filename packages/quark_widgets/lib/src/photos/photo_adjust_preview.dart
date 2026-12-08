import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';

import '../core/quark_loader.dart';
import '../theme/quark_tokens.dart';

/// The photo editor's picture: an encoded preview of the photo with its
/// adjustments (#4204), fitted inside the space it is given.
///
/// The caller fetches the preview and hands its bytes in as [image]. While a
/// newer one is on its way, [isUpdating] keeps the last one showing with a
/// small [QuarkLoader] in its corner, so the photo never blinks out as a
/// slider moves. With no [image] yet it shows a [QuarkLoader] alone, or
/// [error] when the preview could not be drawn; an [error] over a preview
/// that did draw shows beneath it, the last good preview staying in place.
///
/// Key prefixes: `photo_adjust_preview`, `photo_adjust_preview_updating`,
/// `photo_adjust_preview_error`.
///
/// ```dart
/// PhotoAdjustPreview(
///   image: controller.preview,
///   isUpdating: controller.isPreviewing,
///   error: previewError == null
///       ? null
///       : Errors.message(previewError, 'show the photo'),
/// );
/// ```
class PhotoAdjustPreview extends StatelessWidget {
  /// Creates the preview.
  const PhotoAdjustPreview({
    required this.image,
    this.isUpdating = false,
    this.error,
    super.key,
  });

  /// The encoded preview (a JPEG), or null until the first one arrives.
  final Uint8List? image;

  /// Whether a newer preview is being drawn.
  final bool isUpdating;

  /// What went wrong drawing the preview, worded for the person, or null.
  final String? error;

  @override
  Widget build(BuildContext context) {
    final tokens = QuarkTokens.of(context);
    final image = this.image;
    final error = this.error;
    final errorText = error == null
        ? null
        : Text(
            error,
            key: const ValueKey('photo_adjust_preview_error'),
            textAlign: TextAlign.center,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          );
    if (image == null) {
      return Center(
        child: Padding(
          padding: EdgeInsets.all(tokens.spacingMd),
          child: errorText ?? const QuarkLoader(size: 32),
        ),
      );
    }
    return Column(
      children: [
        Expanded(
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(
                image,
                key: const ValueKey('photo_adjust_preview'),
                fit: BoxFit.contain,
                gaplessPlayback: true,
              ),
              if (isUpdating)
                Positioned(
                  top: tokens.spacingSm,
                  right: tokens.spacingSm,
                  child: const QuarkLoader(
                    key: ValueKey('photo_adjust_preview_updating'),
                    size: 20,
                  ),
                ),
            ],
          ),
        ),
        if (errorText != null)
          Padding(padding: EdgeInsets.all(tokens.spacingSm), child: errorText),
      ],
    );
  }
}
