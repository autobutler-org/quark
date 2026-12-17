import 'dart:js_interop';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:web/web.dart' as web;

/// Whether the screen the browser draws on is HDR: the
/// `(dynamic-range: high)` media query.
bool screenShowsHdr() => web.window.matchMedia('(dynamic-range: high)').matches;

/// Returns the browser's current HDR display capability synchronously.
Future<bool> refreshScreenShowsHdr() => Future.value(screenShowsHdr());

/// Whether this platform's HDR photo view decodes original HEIC bytes.
/// Browsers cannot decode HEIC originals reliably, so web keeps SDR previews.
bool supportsHdrHeic() => false;

/// Clears the cached HDR display capability between tests (no-op on web).
@visibleForTesting
void resetHdrCapabilityCache() {}

/// The photo in [bytes] drawn by the browser in an `<img>`, which applies an
/// HDR gain map (Ultra HDR, ISO 21496-1) where Flutter's engine draws only
/// the SDR base image (#4193).
///
/// It fills the box it is given and fits the photo inside it, as
/// `BoxFit.contain` does, so laid over Flutter's own image of the same bytes
/// it lands on exactly its pixels. It stays hidden until the browser has
/// decoded it, and for good when it cannot, so the image under it shows
/// meanwhile. Pointer events pass through it to the viewer's gestures.
class HdrPhotoLayer extends StatelessWidget {
  /// Creates the browser's image of the photo in [bytes].
  const HdrPhotoLayer({required this.bytes, super.key});

  /// The photo's original file, gain map included.
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) => HtmlElementView.fromTagName(
    // New bytes get a new element; the element is only set up when created.
    key: ObjectKey(bytes),
    tagName: 'img',
    onElementCreated: (element) {
      final img = element as web.HTMLImageElement;
      final url = web.URL.createObjectURL(web.Blob([bytes.toJS].toJS));
      img.style
        ..width = '100%'
        ..height = '100%'
        ..objectFit = 'contain'
        ..pointerEvents = 'none'
        ..visibility = 'hidden';
      img.alt = '';
      // The decoded image outlives its URL, so the URL is let go of once the
      // browser has read it, either way.
      img.onload = (web.Event _) {
        img.style.visibility = 'visible';
        web.URL.revokeObjectURL(url);
      }.toJS;
      img.onerror = (web.Event _) {
        web.URL.revokeObjectURL(url);
      }.toJS;
      img.src = url;
    },
  );
}
