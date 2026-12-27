import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/computer_background_macos.dart';
import 'package:quark/services/computer_conditions_macos.dart';
import 'package:quark/services/computer_folder_access.dart';

/// What the macOS runner says about the Mac, and what it is asked to do
/// (#5683).
void main() {
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  final calls = <MethodCall>[];
  Object? answer;

  setUp(() {
    calls.clear();
    answer = null;
    messenger.setMockMethodCallHandler(macComputerChannel, (call) async {
      calls.add(call);
      if (answer case final Exception e) throw e;
      return answer;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(macComputerChannel, null));

  Map<String, Object?> said({
    bool isMetered = false,
    bool isLowPowerMode = false,
    int? batteryPercent,
  }) => {
    'isMetered': isMetered,
    'isLowPowerMode': isLowPowerMode,
    'batteryPercent': batteryPercent,
  };

  /// Calls the app as the runner does.
  Future<void> hear(String method, [Object? arguments]) =>
      messenger.handlePlatformMessage(
        macComputerChannel.name,
        macComputerChannel.codec.encodeMethodCall(
          MethodCall(method, arguments),
        ),
        (_) {},
      );

  group('the network and the battery', () {
    late MacComputerConditions conditions;
    setUp(() {
      conditions = MacComputerConditions();
      addTearDown(conditions.dispose);
    });

    test('are asked for', () async {
      answer = said(isMetered: true);
      await conditions.refresh();
      expect(conditions.isMetered, isTrue);
      expect(conditions.isSavingPower, isFalse);
    });

    test('a battery holds backup up below 20%, and not on power', () async {
      for (final (saysSo, saves) in [
        (said(batteryPercent: 19), true),
        (said(batteryPercent: 20), false),
        (said(), false),
        (said(isLowPowerMode: true, batteryPercent: 90), true),
      ]) {
        answer = saysSo;
        await conditions.refresh();
        expect(conditions.isSavingPower, saves, reason: '$saysSo');
      }
    });

    test('are heard about when they change, as is waking up', () async {
      var changes = 0;
      var wakes = 0;
      conditions.addListener(() => changes++);
      conditions.wakes.addListener(() => wakes++);
      answer = said();
      await conditions.refresh();
      await hear('conditions', said(isMetered: true));
      expect(conditions.isMetered, isTrue);
      expect(changes, 1);
      await hear('woke');
      expect(wakes, 1);
    });

    test('a Mac that cannot say is on power and not metered', () async {
      answer = said(isMetered: true, isLowPowerMode: true);
      await conditions.refresh();
      answer = PlatformException(code: 'conditions');
      await conditions.refresh();
      expect(conditions.isMetered, isFalse);
      expect(conditions.isSavingPower, isFalse);
    });
  });

  group('running with the window closed', () {
    test('needs macOS 13', () {
      bool on(String version) =>
          MacComputerBackground(version: version).isSupported;
      expect(on('Version 12.7.6 (Build 21H1320)'), isFalse);
      expect(on('Version 13.0 (Build 22A380)'), isTrue);
      expect(on('Version 26.6.2 (Build 25G83)'), isTrue);
      expect(on(''), isFalse);
    });

    test('registers with the system to start at login', () async {
      final mac = MacComputerBackground(version: 'Version 26.0');
      await mac.setStartsAtLogin(true);
      await mac.setStartsAtLogin(false);
      expect(calls.map((call) => call.method).toSet(), {'setStartsAtLogin'});
      expect(calls.map((call) => call.arguments), [true, false]);
    });

    test('hides the window, unless the person chose Quit', () async {
      final mac = MacComputerBackground(version: 'Version 26.0');
      answer = true;
      expect(await mac.hideWindow(), isTrue);
      answer = false;
      expect(await mac.hideWindow(), isFalse);
      answer = null;
      await mac.showWindow();
      expect(calls.last.method, 'showWindow');
    });
  });
}
