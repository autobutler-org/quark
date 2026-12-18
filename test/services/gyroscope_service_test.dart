import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/gyroscope_service.dart';
import 'package:quark/services/gyroscope_service_io.dart';

/// #4506: raw gyroscope integration and graceful platform availability checks.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('GyroscopeIntegrator', () {
    test('skips the first sample and records its timestamp', () {
      final integrator = GyroscopeIntegrator();
      expect(integrator.addSample(1.0, -2.0, 0.5, 10.0), isNull);

      final second = integrator.addSample(1.0, -2.0, 0.5, 10.05);
      expect(second, isNotNull);
      expect(second!.dx, closeTo(0.1, 1e-9));
      expect(second.dy, closeTo(0.05, 1e-9));
    });

    test('maps portrait device angular rates to natural look deltas', () {
      final integrator = GyroscopeIntegrator();
      integrator.addSample(0, 0, 0, 1.0);

      // Turning phone right is clockwise around +Y (y < 0) -> positive dYaw.
      final turnRight = integrator.addSample(0, -1.5, 0, 1.02);
      expect(turnRight!.dx, closeTo(0.03, 1e-9));
      expect(turnRight.dy, closeTo(0, 1e-9));

      // Tilting phone up is counter-clockwise around +X (x > 0) -> positive dPitch.
      final tiltUp = integrator.addSample(2.0, 0, 0, 1.04);
      expect(tiltUp!.dx, closeTo(0, 1e-9));
      expect(tiltUp.dy, closeTo(0.04, 1e-9));

      // Roll around +Z does not turn yaw or pitch.
      final rollOnly = integrator.addSample(0, 0, 3.0, 1.06);
      expect(rollOnly, Offset.zero);
    });

    test('clamps large timestamp gaps to maxStepSeconds', () {
      final integrator = GyroscopeIntegrator();
      integrator.addSample(0, 0, 0, 1.0);

      // A 5-second pause integrates as at most 0.1 s.
      final delta = integrator.addSample(2.0, -3.0, 0, 6.0);
      expect(
        delta!.dx,
        closeTo(3.0 * GyroscopeIntegrator.maxStepSeconds, 1e-9),
      );
      expect(delta.dy, closeTo(2.0 * GyroscopeIntegrator.maxStepSeconds, 1e-9));
    });

    test('ignores zero, negative, and non-finite samples', () {
      final integrator = GyroscopeIntegrator();
      integrator.addSample(0, 0, 0, 5.0);

      expect(integrator.addSample(1.0, 1.0, 0, 5.0), isNull);
      expect(integrator.addSample(1.0, 1.0, 0, 4.9), isNull);
      expect(integrator.addSample(double.nan, 0, 0, 5.05), isNull);
      expect(integrator.addSample(0, double.infinity, 0, 5.05), isNull);

      // Next valid sample integrates from 5.0 (unchanged by invalid samples).
      final valid = integrator.addSample(1.0, -1.0, 0, 5.05);
      expect(valid!.dx, closeTo(0.05, 1e-9));
      expect(valid.dy, closeTo(0.05, 1e-9));

      // Reset clears the timestamp so the next sample is skipped again.
      integrator.reset();
      expect(integrator.addSample(1.0, -1.0, 0, 5.10), isNull);
    });
  });

  group('GyroscopeService', () {
    test('reports unavailable gracefully in tests and on desktop', () async {
      expect(await GyroscopeService.instance.isAvailable(), isFalse);
      expect(await GyroscopeService.instance.lookDeltas().isEmpty, isTrue);
    });

    test(
      'treats MissingPluginException and PlatformException as false',
      () async {
        const channel = MethodChannel('org.autobutler.quark/gyroscope_test');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

        // No handler registered -> MissingPluginException -> false.
        expect(await queryGyroscopeAvailability(channel), isFalse);

        // PlatformException -> false.
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: 'sensor_error'),
        );
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        expect(await queryGyroscopeAvailability(channel), isFalse);

        // Channel answers true -> true.
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'isAvailable');
          return true;
        });
        expect(await queryGyroscopeAvailability(channel), isTrue);
      },
    );
  });
}
