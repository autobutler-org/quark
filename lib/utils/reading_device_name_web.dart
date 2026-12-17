import 'package:quark/utils/device_label.dart';
import 'package:web/web.dart' as web;

/// Resolves this browser's human-readable name for reading sync (#4849),
/// such as "Chrome on macOS".
Future<String> platformReadingDeviceName() async {
  final ua = web.window.navigator.userAgent;
  final label = deviceLabel(ua);
  return label == 'Unknown device' ? 'Web browser' : label;
}
