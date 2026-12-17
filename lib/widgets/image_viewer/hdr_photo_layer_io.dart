import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Platform channel for querying display HDR capability on mobile (#4502).
const hdrPhotoChannel = MethodChannel('org.autobutler.quark/hdr_photo');

/// Platform view type registered natively for HDR photo rendering (#4502).
const hdrPhotoViewType = 'org.autobutler.quark/hdr_photo_view';

bool _cachedScreenShowsHdr = false;

/// Whether this screen can show a photo's HDR gain map. Returns the last value
/// fetched by [refreshScreenShowsHdr] on iOS, and false on desktop builds
/// where Flutter draws no extended dynamic range (#4193, #4502).
bool screenShowsHdr() =>
    defaultTargetPlatform == TargetPlatform.iOS && _cachedScreenShowsHdr;

/// Queries the native display for extended dynamic range capability, caches
/// the answer for [screenShowsHdr], and returns it (#4502).
Future<bool> refreshScreenShowsHdr() async {
  if (defaultTargetPlatform != TargetPlatform.iOS) {
    _cachedScreenShowsHdr = false;
    return false;
  }
  try {
    final supported =
        await hdrPhotoChannel.invokeMethod<bool>('screenShowsHdr') ?? false;
    _cachedScreenShowsHdr = supported;
    return supported;
  } on MissingPluginException {
    _cachedScreenShowsHdr = false;
    return false;
  } on PlatformException {
    _cachedScreenShowsHdr = false;
    return false;
  }
}

/// Whether this platform's native HDR photo view can decode original HEIC
/// bytes with their gain map (#4502).
bool supportsHdrHeic() => defaultTargetPlatform == TargetPlatform.iOS;

/// Clears the cached HDR display capability between tests.
@visibleForTesting
void resetHdrCapabilityCache() {
  _cachedScreenShowsHdr = false;
}

/// The photo in [bytes] drawn by the platform's own image view, which applies
/// an HDR gain map where Flutter's engine draws only the SDR base image
/// (#4193, #4502).
///
/// On iOS 17+ this embeds a `UIImageView` with
/// `preferredImageDynamicRange = .high` via [UiKitView], leaving touch events
/// to Flutter's zoom, pan, paging, and swipe-down gestures. On desktop builds
/// it renders empty.
class HdrPhotoLayer extends StatelessWidget {
  /// Creates the native HDR image layer for the photo in [bytes].
  const HdrPhotoLayer({required this.bytes, super.key});

  /// The photo's original file, gain map included.
  final Uint8List bytes;

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      return const SizedBox.shrink();
    }
    return UiKitView(
      // New bytes get a new platform view; the native view decodes on creation.
      key: ObjectKey(bytes),
      viewType: hdrPhotoViewType,
      layoutDirection: TextDirection.ltr,
      hitTestBehavior: PlatformViewHitTestBehavior.transparent,
      creationParams: <String, Object>{'bytes': bytes},
      creationParamsCodec: const StandardMessageCodec(),
      gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
    );
  }
}
