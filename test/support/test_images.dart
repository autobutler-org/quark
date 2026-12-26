import 'dart:convert';
import 'dart:typed_data';

/// A valid 64x64 solid PNG for viewer and thumbnail tests that need real
/// decodable image bytes.
///
/// Copy with `Uint8List.fromList(testPng64)` when a test asserts distinct
/// object identity via `same(...)`.
final Uint8List testPng64 = Uint8List.fromList(
  base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAT0lEQVR42u3P'
    'QQkAAAgEsIttCIMZywi+hcEKLNXzWgQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE'
    'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQELgvWNcGlSbHPawAAAABJRU5ErkJg'
    'gg==',
  ),
);
