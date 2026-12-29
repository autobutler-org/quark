import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/push_notifications_controller.dart';
import 'package:quark/services/push_channel.dart';
import 'package:quark/services/push_service.dart';

class _FakePushBridge implements PushBridge {
  Future<void> Function(String token, bool sandbox)? onToken;
  bool available = true;
  int registerCalls = 0;
  int clearCalls = 0;
  final List<({String baseUrl, String wakeToken, String? pin})> savedContexts =
      [];

  @override
  Future<bool> isAvailable() async => available;

  @override
  void listen({
    required Future<void> Function(String token, bool sandbox) onToken,
  }) {
    this.onToken = onToken;
  }

  @override
  Future<void> registerForRemoteNotifications() async {
    registerCalls++;
  }

  @override
  Future<void> saveWakeContext({
    required String baseUrl,
    required String wakeToken,
    String? pinnedCertSha256,
  }) async {
    savedContexts.add((
      baseUrl: baseUrl,
      wakeToken: wakeToken,
      pin: pinnedCertSha256,
    ));
  }

  @override
  Future<void> clearWakeContext() async {
    clearCalls++;
  }
}

/// The phone's notification permission, answering [areAllowed] and running
/// [ask] when the app asks for it.
LocalAlertsPermissionController _permission({
  required bool Function() areAllowed,
  void Function()? ask,
}) {
  final permission = LocalAlertsPermissionController(
    isSupported: () => true,
    areAllowed: () async => areAllowed(),
    askPermission: () async {
      ask?.call();
      return areAllowed();
    },
    loadAsked: () async => false,
    saveAsked: () async {},
  );
  addTearDown(permission.dispose);
  return permission;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'registers APNs token with Quark and stores isolated wake context',
    () async {
      final session = ValueNotifier<String?>('session-tok');
      final host = ValueNotifier<String?>('https://quark.local');
      final bridge = _FakePushBridge();
      final registered = <({String deviceId, String token, bool sandbox})>[];
      final unregistered = <String>[];

      final controller = PushNotificationsController(
        bridge: bridge,
        session: () => session,
        activeHost: () => host,
        resolvedBaseUrl: () => 'https://quark.local',
        pinnedCertFor: (_) => 'deadbeef',
        permission: _permission(areAllowed: () => true),
        loadOrCreateDeviceId: () async => 'ios-device-1',
        registerToken:
            ({required deviceId, required token, sandbox = false}) async {
              registered.add((
                deviceId: deviceId,
                token: token,
                sandbox: sandbox,
              ));
              return PushRegistration(
                deviceId: deviceId,
                platform: 'ios',
                wakeToken: 'wake-secret-123',
              );
            },
        unregisterToken: (id) async => unregistered.add(id),
      );

      await controller.start();
      expect(bridge.registerCalls, 1);

      await bridge.onToken!('0123456789abcdef', true);
      expect(registered, [
        (deviceId: 'ios-device-1', token: '0123456789abcdef', sandbox: true),
      ]);
      expect(bridge.savedContexts, [
        (
          baseUrl: 'https://quark.local',
          wakeToken: 'wake-secret-123',
          pin: 'deadbeef',
        ),
      ]);

      // Explicit sign-out unregisters token on Quark and clears wake context.
      await controller.unregisterCurrentDevice();
      expect(unregistered, ['ios-device-1']);
      expect(bridge.clearCalls, 1);

      controller.dispose();
    },
  );

  test(
    'falls back from loopback remote-access proxy to saved home URL for extension wake context',
    () async {
      final session = ValueNotifier<String?>('session-tok');
      final host = ValueNotifier<String?>('https://home.local');
      final bridge = _FakePushBridge();

      final controller = PushNotificationsController(
        bridge: bridge,
        session: () => session,
        activeHost: () => host,
        resolvedBaseUrl: () => 'http://127.0.0.1:41234',
        pinnedCertFor: (url) => url == 'https://home.local' ? 'home-pin' : null,
        permission: _permission(areAllowed: () => true),
        loadOrCreateDeviceId: () async => 'ios-device-2',
        registerToken:
            ({required deviceId, required token, sandbox = false}) async =>
                PushRegistration(
                  deviceId: deviceId,
                  platform: 'ios',
                  wakeToken: 'wake-home',
                ),
        unregisterToken: (_) async {},
      );

      await controller.start();
      await bridge.onToken!('112233', false);
      expect(bridge.savedContexts, [
        (
          baseUrl: 'https://home.local',
          wakeToken: 'wake-home',
          pin: 'home-pin',
        ),
      ]);

      // Session clearing wipes wake context even without explicit call.
      session.value = null;
      await Future<void>.delayed(Duration.zero);
      expect(bridge.clearCalls, 1);

      controller.dispose();
    },
  );

  group('when notifications become allowed after launch', () {
    late bool allowed;
    late _FakePushBridge bridge;
    late LocalAlertsPermissionController permission;
    late PushNotificationsController controller;

    setUp(() {
      allowed = false;
      bridge = _FakePushBridge();
      permission = _permission(
        areAllowed: () => allowed,
        ask: () => allowed = true,
      );
      final session = ValueNotifier<String?>('session-tok');
      final host = ValueNotifier<String?>('https://quark.local');
      controller = PushNotificationsController(
        bridge: bridge,
        session: () => session,
        activeHost: () => host,
        resolvedBaseUrl: () => 'https://quark.local',
        pinnedCertFor: (_) => null,
        permission: permission,
        loadOrCreateDeviceId: () async => 'ios-device-3',
        registerToken:
            ({required deviceId, required token, sandbox = false}) async =>
                PushRegistration(
                  deviceId: deviceId,
                  platform: 'ios',
                  wakeToken: 'wake',
                ),
        unregisterToken: (_) async {},
      );
      addTearDown(controller.dispose);
    });

    Future<void> leaveAndReturn() async {
      for (final state in const [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
          state,
        );
      }
      await pumpEventQueue();
    }

    test('registers once for a grant given in the app', () async {
      await controller.start();
      expect(bridge.registerCalls, 0);

      await permission.requestPermission();
      await leaveAndReturn();
      await permission.requestPermission();
      await pumpEventQueue();

      expect(bridge.registerCalls, 1);
    });

    test('registers on return from iOS Settings', () async {
      await controller.start();
      await leaveAndReturn();
      expect(bridge.registerCalls, 0);

      allowed = true;
      await leaveAndReturn();

      expect(bridge.registerCalls, 1);
    });

    test('registers once at launch when already allowed', () async {
      allowed = true;
      await Future.wait([permission.start(), controller.start()]);
      await pumpEventQueue();

      expect(bridge.registerCalls, 1);
    });

    test('does nothing where the app takes no push', () async {
      bridge.available = false;
      await controller.start();
      await permission.requestPermission();
      await pumpEventQueue();
      expect(bridge.registerCalls, 0);
    });

    test('does nothing once disposed', () async {
      await controller.start();
      controller.dispose();
      await permission.requestPermission();
      await pumpEventQueue();
      expect(bridge.registerCalls, 0);
    });
  });

  group('on a Mac', () {
    setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    ({PushNotificationsController controller, List<String> sockets}) mac(
      _FakePushBridge bridge,
    ) {
      final sockets = <String>[];
      final session = ValueNotifier<String?>('session-tok');
      final host = ValueNotifier<String?>('https://quark.local');
      final controller = PushNotificationsController(
        bridge: bridge,
        session: () => session,
        activeHost: () => host,
        resolvedBaseUrl: () => 'https://quark.local',
        pinnedCertFor: (_) => null,
        permission: _permission(areAllowed: () => true),
        nameSocket: sockets.add,
        loadOrCreateDeviceId: () async => 'mac-1',
        registerToken:
            ({required deviceId, required token, sandbox = false}) async =>
                PushRegistration(
                  deviceId: deviceId,
                  platform: 'macos',
                  wakeToken: 'wake',
                ),
        unregisterToken: (_) async {},
      );
      addTearDown(controller.dispose);
      return (controller: controller, sockets: sockets);
    }

    test('the open app names itself, so it gets no push as well', () async {
      final bridge = _FakePushBridge();
      final (:controller, :sockets) = mac(bridge);
      await controller.start();
      expect(sockets, ['mac-1']);
      expect(bridge.registerCalls, 1);
    });

    test('a build not signed for push stays out of it', () async {
      final bridge = _FakePushBridge()..available = false;
      final (:controller, :sockets) = mac(bridge);
      await controller.start();
      await controller.unregisterCurrentDevice();
      expect(sockets, isEmpty);
      expect(bridge.registerCalls, 0);
      expect(bridge.onToken, isNull);
    });
  });
}
