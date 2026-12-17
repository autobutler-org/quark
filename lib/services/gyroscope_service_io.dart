import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:quark/services/gyroscope_service.dart';

/// Platform channels wired in `GyroscopeChannel.kt` on Android and
/// `GyroscopeChannel` in `AppDelegate.swift` on iOS (#4506).
const _methodChannel = MethodChannel('org.autobutler.quark/gyroscope');
const _eventChannel = EventChannel('org.autobutler.quark/gyroscope/events');

bool get _isMobile => Platform.isAndroid || Platform.isIOS;

/// Asks the phone's gyroscope channel whether a gyroscope is present.
///
/// Desktop platforms return false without calling the channel; missing or
/// failing plugins return false gracefully.
Future<bool> gyroscopeIsAvailable() {
  if (!_isMobile) return Future.value(false);
  return queryGyroscopeAvailability(_methodChannel);
}

/// Queries [channel] for `isAvailable`, treating missing or failing plugins as
/// unavailable.
@visibleForTesting
Future<bool> queryGyroscopeAvailability(MethodChannel channel) async {
  try {
    return await channel.invokeMethod<bool>('isAvailable') ?? false;
  } on MissingPluginException {
    return false;
  } on PlatformException {
    return false;
  }
}

/// Streams `(dYaw, dPitch)` look deltas in radians from the phone's gyroscope
/// event channel, returning an empty stream on desktop.
Stream<Offset> gyroscopeLookDeltas() {
  if (!_isMobile) return const Stream.empty();
  final integrator = GyroscopeIntegrator();
  return _eventChannel
      .receiveBroadcastStream()
      .handleError(
        (Object _) {},
        test: (e) => e is MissingPluginException || e is PlatformException,
      )
      .expand((event) {
        if (event is! List || event.length < 4) return const <Offset>[];
        final x = (event[0] as num?)?.toDouble();
        final y = (event[1] as num?)?.toDouble();
        final z = (event[2] as num?)?.toDouble();
        final timestamp = (event[3] as num?)?.toDouble();
        if (x == null || y == null || z == null || timestamp == null) {
          return const <Offset>[];
        }
        final delta = integrator.addSample(x, y, z, timestamp);
        return delta == null ? const <Offset>[] : [delta];
      });
}
