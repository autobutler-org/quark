import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_autofill_cache_io.dart';
import 'package:quark/services/vault_autofill_save.dart';
import 'package:quark/utils/error_text.dart';

/// Method-channel implementation of [VaultAutofillSaveBridge] for Android
/// (#3602).
///
/// Communicates with `VaultAutofillSaveBridge.kt` over
/// `org.autobutler/vault_autofill_save`. Off Android, every method is a no-op
/// without touching the channel.
class MethodChannelVaultAutofillSaveBridge implements VaultAutofillSaveBridge {
  /// Creates a bridge over [channel]. Tests inject a custom channel and
  /// [isSupportedPlatform] predicate.
  MethodChannelVaultAutofillSaveBridge({
    MethodChannel channel = defaultChannel,
    bool Function()? isSupportedPlatform,
  }) : _channel = channel,
       _isSupportedPlatform = isSupportedPlatform ?? (() => Platform.isAndroid);

  /// Platform channel shared with `VaultAutofillSaveBridge.kt`.
  static const MethodChannel defaultChannel = MethodChannel(
    'org.autobutler/vault_autofill_save',
  );

  final MethodChannel _channel;
  final bool Function() _isSupportedPlatform;

  @override
  void registerHandler({
    required Future<VaultAutofillSaveResult> Function(
      VaultAutofillSaveRequest request,
    )
    onSave,
    required Future<VaultAutofillAccountStatus> Function() onCheckStatus,
  }) {
    if (!_isSupportedPlatform()) return;
    _channel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'checkStatus':
          final status = await onCheckStatus();
          return status.wireValue;
        case 'saveLogin':
          final args = call.arguments;
          if (args is! Map) {
            return VaultAutofillSaveFailure(
              VaultAutofillSaveErrorCode.failed,
              Errors.couldNot('save the login'),
            ).toChannelMap();
          }
          final request = VaultAutofillSaveRequest.fromChannelMap(args);
          if (request == null) {
            return VaultAutofillSaveFailure(
              VaultAutofillSaveErrorCode.failed,
              Errors.couldNot('save the login'),
            ).toChannelMap();
          }
          try {
            final result = await onSave(request);
            return result.toChannelMap();
          } finally {
            request.wipe();
          }
        default:
          throw MissingPluginException(
            'Method ${call.method} not implemented on ${_channel.name}',
          );
      }
    });
  }

  @override
  Future<void> markReady() async {
    if (!_isSupportedPlatform()) return;
    try {
      await _channel.invokeMethod<void>('ready');
    } on MissingPluginException {
      // Unsupported platform or test without channel.
    } on PlatformException catch (e) {
      debugPrint('[vault_autofill_save_io.dart] markReady failed: ${e.code}');
    }
  }

  @override
  Future<String?> cacheDirectory({bool create = false}) async {
    if (!_isSupportedPlatform()) return null;
    try {
      final path = await _channel.invokeMethod<String>(
        'autofillCacheDirectory',
        {'create': create},
      );
      if (path == null || path.isEmpty) return null;
      return path;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<Uint8List?> readKeystoreFingerprint(String accountKey) async {
    if (!_isSupportedPlatform() ||
        !VaultAutofillCache.isValidAccountKey(accountKey)) {
      return null;
    }
    try {
      final result = await _channel.invokeMethod<Uint8List>(
        'readKeystoreFingerprint',
        {'accountKey': accountKey},
      );
      if (result == null ||
          result.length != VaultAutofillSaveBridge.fingerprintBytes) {
        return null;
      }
      return result;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> deleteKeystoreKey(String accountKey) async {
    if (!_isSupportedPlatform() ||
        !VaultAutofillCache.isValidAccountKey(accountKey)) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('deleteKeystoreKey', {
        'accountKey': accountKey,
      });
    } on MissingPluginException {
      // Best-effort cleanup.
    } on PlatformException {
      // Best-effort cleanup.
    }
  }

  @override
  void unregisterHandler() {
    if (!_isSupportedPlatform()) return;
    _channel.setMethodCallHandler(null);
  }
}

/// The native Android autofill save bridge instance.
final VaultAutofillSaveBridge vaultAutofillSaveBridge =
    MethodChannelVaultAutofillSaveBridge();

/// Builds a [NativeVaultAutofillCacheStore] backed by [bridge]'s context-safe
/// directory lookup for headless Android save runs (#3602).
VaultAutofillCacheStore createVaultAutofillSaveCacheStore(
  VaultAutofillSaveBridge bridge,
) => NativeVaultAutofillCacheStore(
  directory: ({bool create = false}) => bridge.cacheDirectory(create: create),
);
