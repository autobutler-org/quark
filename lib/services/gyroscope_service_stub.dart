import 'dart:ui' show Offset;

/// Web fallback for `GyroscopeService`: browsers never offer phone motion look.
Future<bool> gyroscopeIsAvailable() => Future.value(false);

/// Web fallback for `GyroscopeService`: always an empty stream.
Stream<Offset> gyroscopeLookDeltas() => const Stream.empty();
