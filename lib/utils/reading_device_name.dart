import 'dart:convert';

import 'package:quark/utils/book_reader_config.dart';
import 'package:quark/utils/reading_device_name_stub.dart'
    if (dart.library.io) 'package:quark/utils/reading_device_name_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/reading_device_name_web.dart'
    as platform;

/// Resolves a human-readable name for this device to send with `PUT
/// /api/v1/reading` (#4849), such as a phone model, computer hostname, or
/// browser label, capped to [BookReaderConfig.maxDeviceNameBytes].
Future<String> readingDeviceName() async =>
    trimReadingDeviceName(await platform.platformReadingDeviceName());

/// Trims [name] and shortens it on Unicode code-point boundaries so its UTF-8
/// encoding never exceeds [maxBytes] (defaults to
/// [BookReaderConfig.maxDeviceNameBytes]).
String trimReadingDeviceName(
  String name, {
  int maxBytes = BookReaderConfig.maxDeviceNameBytes,
}) {
  final trimmed = name.trim();
  if (trimmed.isEmpty || maxBytes <= 0) return '';
  if (utf8.encode(trimmed).length <= maxBytes) return trimmed;
  final buffer = StringBuffer();
  var bytes = 0;
  for (final rune in trimmed.runes) {
    final chunk = String.fromCharCode(rune);
    final chunkBytes = utf8.encode(chunk).length;
    if (bytes + chunkBytes > maxBytes) break;
    buffer.write(chunk);
    bytes += chunkBytes;
  }
  return buffer.toString().trimRight();
}
