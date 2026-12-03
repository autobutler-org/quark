import 'package:flutter/foundation.dart' show kIsWeb;

/// What the viewer's LIVE badge says when a Live Photo's motion cannot be
/// loaded, for example HEVC in a browser that cannot decode it (#4158).
const String liveMotionUnavailableMessage = kIsWeb
    ? "This browser can't play the motion part of this Live Photo."
    : "This device can't play the motion part of this Live Photo.";
