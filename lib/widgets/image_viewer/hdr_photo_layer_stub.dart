import 'dart:typed_data';

import 'package:flutter/widgets.dart';

/// Whether this screen can show a photo's HDR gain map. Off web, Flutter's
/// engine draws no extended dynamic range on any platform, so no (#4193).
bool screenShowsHdr() => false;

/// The non-web stand-in for the HDR photo layer. It is never built:
/// [screenShowsHdr] says no here, so the viewer keeps Flutter's image.
class HdrPhotoLayer extends StatelessWidget {
  /// Creates the stand-in for the photo in [bytes].
  const HdrPhotoLayer({required this.bytes, super.key});

  /// The photo's original file.
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
