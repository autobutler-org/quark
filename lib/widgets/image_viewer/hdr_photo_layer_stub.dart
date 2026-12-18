import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Whether this screen can show a photo's HDR gain map. Without platform
/// support, Flutter's engine draws no extended dynamic range, so no (#4193).
bool screenShowsHdr() => false;

/// Refreshes the cached display HDR capability; always false on the stub.
Future<bool> refreshScreenShowsHdr() => Future.value(screenShowsHdr());

/// Whether this platform's HDR photo view decodes original HEIC bytes.
bool supportsHdrHeic() => false;

/// Clears the cached HDR display capability between tests.
@visibleForTesting
void resetHdrCapabilityCache() {}

/// The stand-in for the HDR photo layer. It is never built:
/// [screenShowsHdr] says no here, so the viewer keeps Flutter's image.
class HdrPhotoLayer extends StatelessWidget {
  /// Creates the stand-in for the photo in [bytes].
  const HdrPhotoLayer({required this.bytes, super.key});

  /// The photo's original file.
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
