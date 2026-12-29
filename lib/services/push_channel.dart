import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Platform bridge for APNs device token registration and isolated wake
/// context storage, on iOS (`PushBridge` in `ios/Runner/AppDelegate.swift`,
/// #5526) and macOS (`macos/Runner/PushChannel.swift`, #5901).
///
/// Everywhere else [isAvailable] is false and the calls do nothing.
abstract class PushBridge {
  /// Whether this app can be woken by a push: on iOS always, and on a Mac only
  /// the App Store's build, since the disk image for testers is not signed for
  /// it. Android stays zero-Google (#1602).
  Future<bool> isAvailable();

  /// Listens for APNs device token callbacks from the system.
  void listen({
    required Future<void> Function(String token, bool sandbox) onToken,
  });

  /// Requests APNs remote notification registration from the system.
  Future<void> registerForRemoteNotifications();

  /// Stores the minimal context (`baseUrl`, `wakeToken`, optional
  /// `pinnedCertSha256`) in the push-isolated Keychain group so
  /// `NotificationServiceExtension` can call `GET /api/v1/push/wake-summary`
  /// without ever accessing session tokens, chat keys, or vault keys.
  Future<void> saveWakeContext({
    required String baseUrl,
    required String wakeToken,
    String? pinnedCertSha256,
  });

  /// Deletes the stored wake context immediately (such as on sign-out).
  Future<void> clearWakeContext();
}

/// MethodChannel implementation over `org.autobutler.quark/push`.
class PushChannel implements PushBridge {
  /// Creates the bridge over [channel].
  const PushChannel([
    this._channel = const MethodChannel('org.autobutler.quark/push'),
  ]);

  final MethodChannel _channel;

  static bool get _hasChannel =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  @override
  Future<bool> isAvailable() async {
    if (!_hasChannel) return false;
    if (defaultTargetPlatform == TargetPlatform.iOS) return true;
    return await _invoke<bool>('isAvailable') ?? false;
  }

  @override
  void listen({
    required Future<void> Function(String token, bool sandbox) onToken,
  }) {
    if (!_hasChannel) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'onToken') {
        final args = call.arguments;
        if (args is Map) {
          final token = args['token'];
          final sandbox = args['sandbox'] == true;
          if (token is String && token.isNotEmpty) {
            await onToken(token, sandbox);
          }
        }
        return null;
      }
      throw MissingPluginException(call.method);
    });
  }

  @override
  Future<void> registerForRemoteNotifications() async {
    if (!_hasChannel) return;
    await _invoke<void>('registerForRemoteNotifications');
  }

  @override
  Future<void> saveWakeContext({
    required String baseUrl,
    required String wakeToken,
    String? pinnedCertSha256,
  }) async {
    if (!_hasChannel) return;
    await _invoke<void>('saveWakeContext', {
      'baseUrl': baseUrl,
      'wakeToken': wakeToken,
      if (pinnedCertSha256 != null && pinnedCertSha256.isNotEmpty)
        'pinnedCertSha256': pinnedCertSha256,
    });
  }

  @override
  Future<void> clearWakeContext() async {
    if (!_hasChannel) return;
    await _invoke<void>('clearWakeContext');
  }

  Future<T?> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments);
    } on PlatformException catch (e) {
      debugPrint('[push_channel.dart] $method failed: $e');
    } on MissingPluginException {
      // Host without the native push channel.
    }
    return null;
  }
}
