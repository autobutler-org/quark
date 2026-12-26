import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Platform bridge for Android's opt-in zero-Google instant chat foreground
/// service (`ChatAlertsForegroundService.kt`, #5525).
///
/// Off Android, [isAvailable] is false and every call is a no-op.
abstract class InstantChatServiceBridge {
  /// Whether this device supports the instant chat foreground service (Android
  /// only).
  bool get isAvailable;

  /// Returns whether the user has opted into the background chat service.
  Future<bool> isEnabled();

  /// Turns the background chat service on or off.
  Future<void> setEnabled(bool enabled);

  /// Registers [onStop] on a headless engine so the native service can cleanly
  /// shut down the background WebSocket when the main UI opens.
  void listenStop(VoidCallback onStop);
}

/// MethodChannel implementation over `org.autobutler.quark/chat_foreground`.
class InstantChatServiceChannel implements InstantChatServiceBridge {
  /// Creates the bridge over [channel].
  const InstantChatServiceChannel([
    this._channel = const MethodChannel('org.autobutler.quark/chat_foreground'),
  ]);

  final MethodChannel _channel;

  @override
  bool get isAvailable =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<bool> isEnabled() async {
    if (!isAvailable) return false;
    try {
      return await _channel.invokeMethod<bool>('isEnabled') ?? false;
    } on PlatformException catch (e) {
      debugPrint('[instant_chat_service_channel.dart] isEnabled failed: $e');
    } on MissingPluginException {
      // Host without native Android channel.
    }
    return false;
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    if (!isAvailable) return;
    try {
      await _channel.invokeMethod<void>('setEnabled', {'enabled': enabled});
    } on PlatformException catch (e) {
      debugPrint('[instant_chat_service_channel.dart] setEnabled failed: $e');
    } on MissingPluginException {
      // Host without native Android channel.
    }
  }

  @override
  void listenStop(VoidCallback onStop) {
    if (!isAvailable) return;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'stop') {
        onStop();
        return null;
      }
      throw MissingPluginException(call.method);
    });
  }
}
