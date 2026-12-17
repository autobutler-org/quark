import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Platform channel for querying display HDR capability and toggling Android's
/// HDR window color mode (#4502, #4503).
const hdrPhotoChannel = MethodChannel('org.autobutler.quark/hdr_photo');

/// Platform view type registered natively for HDR photo rendering (#4502,
/// #4503).
const hdrPhotoViewType = 'org.autobutler.quark/hdr_photo_view';

bool _cachedScreenShowsHdr = false;

bool get _supportsNativeHdr =>
    defaultTargetPlatform == TargetPlatform.iOS ||
    defaultTargetPlatform == TargetPlatform.android;

/// Whether this screen can show a photo's HDR gain map. Returns the last value
/// fetched by [refreshScreenShowsHdr] on iOS and Android, and false on desktop
/// builds where Flutter draws no extended dynamic range (#4193, #4502, #4503).
bool screenShowsHdr() => _supportsNativeHdr && _cachedScreenShowsHdr;

/// Queries the native display for extended dynamic range capability, caches
/// the answer for [screenShowsHdr], and returns it (#4502, #4503).
Future<bool> refreshScreenShowsHdr() async {
  if (!_supportsNativeHdr) {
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
/// (#4193, #4502, #4503).
///
/// On iOS 17+ this embeds a `UIImageView` with
/// `preferredImageDynamicRange = .high` via [UiKitView]. On Android 14+ this
/// embeds an `ImageView` via hybrid composition ([PlatformViewLink] +
/// [AndroidViewSurface]) and toggles the window's HDR color mode while
/// mounted, leaving touch events to Flutter's zoom, pan, paging, and
/// swipe-down gestures. On desktop builds it renders empty.
class HdrPhotoLayer extends StatefulWidget {
  /// Creates the native HDR image layer for the photo in [bytes].
  const HdrPhotoLayer({required this.bytes, super.key});

  /// The photo's original file, gain map included.
  final Uint8List bytes;

  @override
  State<HdrPhotoLayer> createState() => _HdrPhotoLayerState();
}

class _HdrPhotoLayerState extends State<HdrPhotoLayer> {
  bool _androidHdrModeActive = false;

  @override
  void initState() {
    super.initState();
    if (defaultTargetPlatform == TargetPlatform.android) {
      _androidHdrModeActive = true;
      unawaited(_setAndroidHdrMode(true));
    }
  }

  @override
  void dispose() {
    if (_androidHdrModeActive) {
      _androidHdrModeActive = false;
      unawaited(_setAndroidHdrMode(false));
    }
    super.dispose();
  }

  Future<void> _setAndroidHdrMode(bool enabled) async {
    try {
      await hdrPhotoChannel.invokeMethod<void>('setHdrMode', <String, Object>{
        'enabled': enabled,
      });
    } on MissingPluginException {
      // Ignored where the native channel is unavailable (for example, tests).
    } on PlatformException {
      // Non-fatal: the platform view still renders the SDR base image.
    }
  }

  @override
  Widget build(BuildContext context) {
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        return UiKitView(
          // New bytes get a new platform view; the native view decodes on creation.
          key: ObjectKey(widget.bytes),
          viewType: hdrPhotoViewType,
          layoutDirection: TextDirection.ltr,
          hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          creationParams: <String, Object>{'bytes': widget.bytes},
          creationParamsCodec: const StandardMessageCodec(),
          gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
        );
      case TargetPlatform.android:
        return PlatformViewLink(
          // Hybrid composition keeps the Android ImageView's HDR gain map
          // intact instead of flattening through an 8-bit texture (#4503).
          key: ObjectKey(widget.bytes),
          viewType: hdrPhotoViewType,
          surfaceFactory: (context, controller) => AndroidViewSurface(
            controller: controller as AndroidViewController,
            gestureRecognizers: const <Factory<OneSequenceGestureRecognizer>>{},
            hitTestBehavior: PlatformViewHitTestBehavior.transparent,
          ),
          onCreatePlatformView: (params) =>
              PlatformViewsService.initExpensiveAndroidView(
                  id: params.id,
                  viewType: hdrPhotoViewType,
                  layoutDirection: TextDirection.ltr,
                  creationParams: <String, Object>{'bytes': widget.bytes},
                  creationParamsCodec: const StandardMessageCodec(),
                  onFocus: () => params.onFocusChanged(true),
                )
                ..addOnPlatformViewCreatedListener(params.onPlatformViewCreated)
                ..create(),
        );
      default:
        return const SizedBox.shrink();
    }
  }
}
