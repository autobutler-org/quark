import 'package:flutter/foundation.dart' show kIsWeb;

/// What the viewer's HDR badge says where it cannot switch the photo to HDR:
/// a browser on an SDR screen, a HEIC the browser cannot show, or an app
/// build, whose engine draws no HDR yet (#4193).
const String hdrUnavailableMessage = kIsWeb
    ? 'This photo is HDR. This screen or browser shows it in SDR.'
    : 'This photo is HDR. This device shows it in SDR for now.';
