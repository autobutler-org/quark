import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// What the viewer's HDR badge says where it cannot switch the photo to HDR:
/// a browser on an SDR screen, a HEIC the browser or Android cannot show, an
/// SDR phone or older OS (#4502, #4503), or a desktop build whose engine draws
/// no HDR yet (#4193).
String get hdrUnavailableMessage {
  if (kIsWeb) {
    return 'This photo is HDR. This screen or browser shows it in SDR.';
  }
  if (defaultTargetPlatform == TargetPlatform.iOS) {
    return 'This photo is HDR. This screen shows it in SDR.';
  }
  if (defaultTargetPlatform == TargetPlatform.android) {
    return 'This photo is HDR. This device shows it in SDR.';
  }
  return 'This photo is HDR. This device shows it in SDR for now.';
}
