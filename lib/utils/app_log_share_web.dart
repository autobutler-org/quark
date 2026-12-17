import 'dart:ui';

/// The web keeps no app log and has no native file share sheet (#4927).
Future<void> shareAppLogsPlatform(String text, {required Rect origin}) async {
  throw UnsupportedError('Sharing app logs is not available on the web');
}
