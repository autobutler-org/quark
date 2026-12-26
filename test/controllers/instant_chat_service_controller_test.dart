import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/instant_chat_service_controller.dart';
import 'package:quark/services/instant_chat_service_channel.dart';

class _FakeInstantChatBridge implements InstantChatServiceBridge {
  _FakeInstantChatBridge({this.initialEnabled = false});

  final bool initialEnabled;
  bool stored = false;
  final List<bool> calls = [];

  @override
  bool get isAvailable => true;

  @override
  Future<bool> isEnabled() async {
    stored = initialEnabled;
    return stored;
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    stored = enabled;
    calls.add(enabled);
  }

  @override
  void listenStop(VoidCallback onStop) {}
}

void main() {
  test(
    'requests notification permission before enabling and stays off if refused',
    () async {
      final session = ValueNotifier<String?>('tok');
      final bridge = _FakeInstantChatBridge();
      var granted = false;

      final controller = InstantChatServiceController(
        bridge: bridge,
        session: () => session,
        areAllowed: () async => false,
        requestPermission: () async => granted,
      );

      await controller.start();
      expect(controller.hasLoaded, isTrue);
      expect(controller.enabled, isFalse);

      // Refused permission keeps service off.
      expect(await controller.setEnabled(true), isFalse);
      expect(controller.enabled, isFalse);
      expect(bridge.calls, isEmpty);

      // Granted permission enables the service.
      granted = true;
      expect(await controller.setEnabled(true), isTrue);
      expect(controller.enabled, isTrue);
      expect(bridge.calls, [true]);

      // Turning off stops the service.
      expect(await controller.setEnabled(false), isFalse);
      expect(controller.enabled, isFalse);
      expect(bridge.calls, [true, false]);

      controller.dispose();
    },
  );

  test('stops foreground service automatically on sign-out', () async {
    final session = ValueNotifier<String?>('tok');
    final bridge = _FakeInstantChatBridge(initialEnabled: true);

    final controller = InstantChatServiceController(
      bridge: bridge,
      session: () => session,
      areAllowed: () async => true,
      requestPermission: () async => true,
    );

    await controller.start();
    expect(controller.enabled, isTrue);

    session.value = null;
    await Future<void>.delayed(Duration.zero);
    expect(controller.enabled, isFalse);
    expect(bridge.calls, [false]);

    controller.dispose();
  });
}
