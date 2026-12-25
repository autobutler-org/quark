import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/reader_brightness_service.dart';
import 'package:quark/utils/reader_config.dart';

/// Unit tests for `ReaderBrightnessService` (#5482): unsupported platform
/// safety, 5% minimum brightness floor, session persistence across EPUB and
/// PDF reader leases, overlapping route transitions, background/foreground
/// lifecycle restoration, external OS Control Center takeover, Match device,
/// and native channel protocol.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'unsupported platforms hide brightness and perform no hardware calls',
    () {
      final calls = <String>[];
      final service = ReaderBrightnessService(
        isSupported: false,
        getSystemBrightness: () async {
          calls.add('get');
          return 0.65;
        },
        setHardwareBrightness: (value) async => calls.add('set:$value'),
        suspendHardwareBrightness: () async => calls.add('suspend'),
        resetHardwareBrightness: () async => calls.add('reset'),
      );
      addTearDown(service.dispose);

      final lease = Object();
      service.attachReader(lease);
      service.setBrightnessStep(2);
      service.onAppLifecycleStateChanged(AppLifecycleState.paused);
      service.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      service.matchDevice();
      service.detachReader(lease);

      expect(service.isSupported, isFalse);
      expect(service.isMatchingDevice, isTrue);
      expect(calls, isEmpty);
    },
  );

  test('starts at Match device, queries system brightness, clamps 5% floor, '
      'carries override across reader leases, and restores on close', () async {
    final calls = <String>[];
    var systemBrightness = 0.75;
    final service = ReaderBrightnessService(
      isSupported: true,
      getSystemBrightness: () async {
        calls.add('get');
        return systemBrightness;
      },
      setHardwareBrightness: (value) async =>
          calls.add('set:${value.toStringAsFixed(2)}'),
      suspendHardwareBrightness: () async => calls.add('suspend'),
      resetHardwareBrightness: () async => calls.add('reset'),
    );
    addTearDown(service.dispose);

    expect(service.isMatchingDevice, isTrue);
    expect(service.overrideBrightness, isNull);

    // Attach first reader (e.g. EPUB).
    final epubLease = Object();
    service.attachReader(epubLease);
    await Future<void>.delayed(Duration.zero);
    expect(calls, ['get']);
    expect(service.deviceBrightness, 0.75);
    expect(service.brightnessStep, 7); // 75%

    // Step down to minimum floor: step 0 is 5% (0.05), never 0.0.
    service.setBrightnessStep(-3);
    expect(service.isMatchingDevice, isFalse);
    expect(service.overrideBrightness, ReaderConfig.minBrightness);
    expect(service.overrideBrightness, 0.05);
    expect(service.brightnessStep, 0);
    expect(calls.last, 'set:0.05');

    // Step up to 45% (step 4).
    service.setBrightnessStep(4);
    expect(service.overrideBrightness, 0.45);
    expect(calls.last, 'set:0.45');

    // Close EPUB: hardware brightness restores immediately, session override
    // remains remembered for the next book opened in this session.
    service.detachReader(epubLease);
    expect(service.hasActiveReader, isFalse);
    expect(service.overrideBrightness, 0.45);
    expect(calls.last, 'reset');

    // Open PDF in the same session: 45% re-applies immediately.
    final pdfLease = Object();
    service.attachReader(pdfLease);
    expect(service.hasActiveReader, isTrue);
    expect(service.overrideBrightness, 0.45);
    expect(calls.last, 'set:0.45');

    // Close PDF: restores system brightness again.
    service.detachReader(pdfLease);
    expect(calls.last, 'reset');
  });

  test(
    'overlapping reader route transition keeps brightness applied until last '
    'reader detaches',
    () {
      final calls = <String>[];
      final service = ReaderBrightnessService(
        isSupported: true,
        getSystemBrightness: () async => 0.55,
        setHardwareBrightness: (value) async =>
            calls.add('set:${value.toStringAsFixed(2)}'),
        suspendHardwareBrightness: () async => calls.add('suspend'),
        resetHardwareBrightness: () async => calls.add('reset'),
      );
      addTearDown(service.dispose);

      final firstBook = Object();
      final nextBook = Object();

      service.attachReader(firstBook);
      service.setBrightnessStep(2); // 0.25
      expect(calls, ['set:0.25']);

      // Next route mounts before previous route disposes.
      service.attachReader(nextBook);
      service.detachReader(firstBook);
      expect(calls.where((c) => c == 'reset'), isEmpty);

      // Closing the second book restores hardware brightness.
      service.detachReader(nextBook);
      expect(calls.last, 'reset');
    },
  );

  test('restores system brightness on background lifecycle transitions and '
      're-applies on resumed unless external OS takeover occurred', () async {
    final calls = <String>[];
    final externalChanges = StreamController<double>.broadcast();
    addTearDown(externalChanges.close);

    final service = ReaderBrightnessService(
      isSupported: true,
      getSystemBrightness: () async => 0.65,
      setHardwareBrightness: (value) async =>
          calls.add('set:${value.toStringAsFixed(2)}'),
      suspendHardwareBrightness: () async => calls.add('suspend'),
      resetHardwareBrightness: () async => calls.add('reset'),
      externalBrightnessChanges: externalChanges.stream,
    );
    addTearDown(service.dispose);

    final pdfLease = Object();
    service.attachReader(pdfLease);
    service.setBrightnessStep(3); // 0.35
    expect(calls, ['set:0.35']);

    // Moving to inactive/paused suspends override once (idempotent across
    // inactive -> hidden -> paused).
    service.onAppLifecycleStateChanged(AppLifecycleState.inactive);
    service.onAppLifecycleStateChanged(AppLifecycleState.hidden);
    service.onAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(calls, ['set:0.35', 'suspend']);

    // Resuming while reader is still open re-applies 0.35.
    service.onAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(calls, ['set:0.35', 'suspend', 'set:0.35']);

    // Now simulate opening iOS Control Center (inactive) and dragging the OS
    // brightness slider manually to 0.85: reverts to Match device instead of
    // snapping back to 0.35 on resume.
    service.onAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(calls.last, 'suspend');

    externalChanges.add(0.85);
    await Future<void>.delayed(Duration.zero);

    expect(service.isMatchingDevice, isTrue);
    expect(service.overrideBrightness, isNull);
    expect(service.deviceBrightness, 0.85);
    expect(service.brightnessStep, 8);

    service.onAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(
      calls.where((c) => c == 'set:0.35'),
      hasLength(2),
      reason: 'Manual OS brightness takeover must not be overwritten',
    );
  });

  test(
    'matchDevice clears active override and resets hardware immediately',
    () {
      final calls = <String>[];
      final service = ReaderBrightnessService(
        isSupported: true,
        getSystemBrightness: () async => 0.55,
        setHardwareBrightness: (value) async =>
            calls.add('set:${value.toStringAsFixed(2)}'),
        suspendHardwareBrightness: () async => calls.add('suspend'),
        resetHardwareBrightness: () async => calls.add('reset'),
      );
      addTearDown(service.dispose);

      final lease = Object();
      service.attachReader(lease);
      service.setBrightnessStep(1); // 0.15
      expect(service.isMatchingDevice, isFalse);

      service.matchDevice();
      expect(service.isMatchingDevice, isTrue);
      expect(service.overrideBrightness, isNull);
      expect(calls, ['set:0.15', 'reset']);
    },
  );

  test(
    'invokes org.autobutler.quark/screen_brightness method channel',
    () async {
      const channel = MethodChannel('org.autobutler.quark/screen_brightness');
      final recorded = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            recorded.add(call);
            if (call.method == 'getSystemBrightness') return 0.45;
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final service = ReaderBrightnessService(
        isSupported: true,
        externalBrightnessChanges: const Stream<double>.empty(),
      );
      addTearDown(service.dispose);

      final lease = Object();
      service.attachReader(lease);
      await Future<void>.delayed(Duration.zero);
      expect(service.deviceBrightness, 0.45);

      service.setBrightnessStep(8); // 0.85
      await Future<void>.delayed(Duration.zero);

      service.onAppLifecycleStateChanged(AppLifecycleState.paused);
      await Future<void>.delayed(Duration.zero);

      service.onAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(Duration.zero);

      service.detachReader(lease);
      await Future<void>.delayed(Duration.zero);

      expect(
        [for (final call in recorded) call.method],
        [
          'getSystemBrightness',
          'setBrightness',
          'suspendBrightness',
          'setBrightness',
          'resetBrightness',
        ],
      );
      expect(recorded[1].arguments, {'brightness': 0.85});
    },
  );
}
