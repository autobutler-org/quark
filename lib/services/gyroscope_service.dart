import 'dart:ui' show Offset;

import 'package:quark/services/gyroscope_service_stub.dart'
    if (dart.library.io) 'package:quark/services/gyroscope_service_io.dart';

/// A source of angular camera-look deltas from the device's gyroscope (#4506).
///
/// Each emitted [Offset] holds `(dYaw, dPitch)` in radians: positive `dx`
/// turns the view right and positive `dy` tilts it up, matching `SphereView`
/// and `PanoramaView`.
abstract class GyroscopeSource {
  /// Whether this device has a gyroscope that can stream look motion.
  Future<bool> isAvailable();

  /// Streams incremental `(dYaw, dPitch)` deltas in radians while subscribed.
  Stream<Offset> lookDeltas();
}

/// Integrates raw device-frame gyroscope samples `(x, y, z)` in rad/s with
/// monotonic timestamps in seconds into incremental `(dYaw, dPitch)` camera
/// look deltas in radians (#4506).
///
/// Both Android's `Sensor.TYPE_GYROSCOPE` and iOS's `CMRotationRate` report
/// right-handed angular rates in portrait device coordinates (+X right, +Y up,
/// +Z out of the screen):
/// - Turning the phone right rotates clockwise around +Y (`y < 0`), so
///   `dYaw = -y * dt` looks right.
/// - Tilting the phone up rotates counter-clockwise around +X (`x > 0`), so
///   `dPitch = x * dt` looks up.
class GyroscopeIntegrator {
  /// Upper bound on any single integration step so a scheduler stall or
  /// background resume never jumps the camera across the scene.
  static const double maxStepSeconds = 0.1;

  double? _lastTimestampSec;

  /// Records the first sample's timestamp and returns null; for each later
  /// sample with a strictly larger timestamp, integrates angular velocity over
  /// the clamped interval and returns `Offset(dYawRadians, dPitchRadians)`.
  Offset? addSample(double x, double y, double z, double timestampSec) {
    if (!x.isFinite || !y.isFinite || !z.isFinite || !timestampSec.isFinite) {
      return null;
    }
    final previous = _lastTimestampSec;
    if (previous == null) {
      _lastTimestampSec = timestampSec;
      return null;
    }
    final rawDt = timestampSec - previous;
    if (rawDt <= 0) return null;
    _lastTimestampSec = timestampSec;
    final dt = rawDt > maxStepSeconds ? maxStepSeconds : rawDt;
    return Offset(-y * dt, x * dt);
  }

  /// Clears the stored timestamp so the next sample starts a fresh sequence.
  void reset() => _lastTimestampSec = null;
}

/// Platform gyroscope service backed by `GyroscopeChannel.kt` on Android and
/// `GyroscopeChannel` in `AppDelegate.swift` on iOS (#4506).
///
/// Desktop and web report [isAvailable] as false and return an empty stream.
class GyroscopeService implements GyroscopeSource {
  const GyroscopeService._();

  /// Shared platform gyroscope source.
  static const GyroscopeSource instance = GyroscopeService._();

  @override
  Future<bool> isAvailable() => gyroscopeIsAvailable();

  @override
  Stream<Offset> lookDeltas() => gyroscopeLookDeltas();
}
