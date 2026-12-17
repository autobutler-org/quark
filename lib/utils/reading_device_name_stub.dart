/// Fallback device name for platforms without `dart:io` or browser APIs
/// (#4849).
Future<String> platformReadingDeviceName() async => 'Quark app';
