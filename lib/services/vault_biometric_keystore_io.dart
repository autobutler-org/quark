import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/account_crypto.dart';
import 'package:quark/services/vault_biometric_keystore.dart';

/// Native method-channel implementation of [VaultBiometricKeystore] for iOS
/// and Android (#3595).
///
/// Desktop platforms (Linux, macOS, Windows) do not register the mobile
/// channel and report biometrics as unavailable.
class MethodChannelVaultBiometricKeystore implements VaultBiometricKeystore {
  /// Creates a keystore backed by [channel]. Tests pass a custom channel and
  /// [isSupportedPlatform] flag.
  MethodChannelVaultBiometricKeystore({
    MethodChannel channel = defaultChannel,
    bool Function()? isSupportedPlatform,
  }) : _channel = channel,
       _isSupportedPlatform =
           isSupportedPlatform ?? (() => Platform.isIOS || Platform.isAndroid);

  /// The channel shared with the iOS and Android native implementations.
  static const MethodChannel defaultChannel = MethodChannel(
    'org.autobutler/vault_keystore',
  );

  static const int _expectedKeyBytes = 32;

  final MethodChannel _channel;
  final bool Function() _isSupportedPlatform;

  @override
  Future<bool> isAvailable() async {
    if (!_isSupportedPlatform()) return false;
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> hasKey(String accountKey) async {
    if (!_isSupportedPlatform()) return false;
    try {
      return await _channel.invokeMethod<bool>('hasKey', {
            'accountKey': accountKey,
          }) ??
          false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<Uint8List?> readFingerprint(String accountKey) async {
    if (!_isSupportedPlatform()) return null;
    try {
      final result = await _channel.invokeMethod<Uint8List>('readFingerprint', {
        'accountKey': accountKey,
      });
      if (result == null ||
          result.length != AccountCrypto.vaultKeyFingerprintBytes) {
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
  Future<VaultBiometricStoreResult> storeKey({
    required String accountKey,
    required Uint8List key,
    required Uint8List fingerprint,
    required String promptTitle,
    required String promptSubtitle,
    required String cancelLabel,
  }) async {
    if (!_isSupportedPlatform()) {
      return const VaultBiometricStoreFailed(
        VaultBiometricFailureReason.unavailable,
      );
    }
    if (key.length != _expectedKeyBytes ||
        fingerprint.length != AccountCrypto.vaultKeyFingerprintBytes) {
      return const VaultBiometricStoreFailed(
        VaultBiometricFailureReason.failed,
      );
    }
    try {
      await _channel.invokeMethod<void>('storeKey', {
        'accountKey': accountKey,
        'key': key,
        'fingerprint': fingerprint,
        'promptTitle': promptTitle,
        'promptSubtitle': promptSubtitle,
        'cancelLabel': cancelLabel,
      });
      return const VaultBiometricStoreOk();
    } on MissingPluginException {
      return const VaultBiometricStoreFailed(
        VaultBiometricFailureReason.unavailable,
      );
    } on PlatformException catch (e) {
      return VaultBiometricStoreFailed(_mapCode(e.code));
    } catch (_) {
      return const VaultBiometricStoreFailed(
        VaultBiometricFailureReason.failed,
      );
    }
  }

  @override
  Future<VaultBiometricLoadResult> loadKey({
    required String accountKey,
    required String promptTitle,
    required String promptSubtitle,
    required String cancelLabel,
  }) async {
    if (!_isSupportedPlatform()) {
      return const VaultBiometricKeyFailed(
        VaultBiometricFailureReason.unavailable,
      );
    }
    try {
      final raw = await _channel.invokeMapMethod<String, dynamic>('loadKey', {
        'accountKey': accountKey,
        'promptTitle': promptTitle,
        'promptSubtitle': promptSubtitle,
        'cancelLabel': cancelLabel,
      });
      final key = raw?['key'];
      final fingerprint = raw?['fingerprint'];
      if (key is Uint8List &&
          fingerprint is Uint8List &&
          key.length == _expectedKeyBytes &&
          fingerprint.length == AccountCrypto.vaultKeyFingerprintBytes) {
        return VaultBiometricKeyLoaded(key: key, fingerprint: fingerprint);
      }
      if (key is Uint8List) {
        key.fillRange(0, key.length, 0);
      }
      return const VaultBiometricKeyFailed(VaultBiometricFailureReason.failed);
    } on MissingPluginException {
      return const VaultBiometricKeyFailed(
        VaultBiometricFailureReason.unavailable,
      );
    } on PlatformException catch (e) {
      return VaultBiometricKeyFailed(_mapCode(e.code));
    } catch (_) {
      return const VaultBiometricKeyFailed(VaultBiometricFailureReason.failed);
    }
  }

  @override
  Future<void> deleteKey(String accountKey) async {
    if (!_isSupportedPlatform()) return;
    try {
      await _channel.invokeMethod<void>('deleteKey', {
        'accountKey': accountKey,
      });
    } on MissingPluginException {
      // Nothing to delete on platforms without the channel.
    } on PlatformException catch (e) {
      debugPrint(
        '[vault_biometric_keystore_io.dart] deleteKey failed: ${e.code}',
      );
    }
  }

  @override
  Future<void> deleteAllKeys() async {
    if (!_isSupportedPlatform()) return;
    try {
      await _channel.invokeMethod<void>('deleteAllKeys');
    } on MissingPluginException {
      // Nothing to delete on platforms without the channel.
    } on PlatformException catch (e) {
      debugPrint(
        '[vault_biometric_keystore_io.dart] deleteAllKeys failed: ${e.code}',
      );
    }
  }

  static VaultBiometricFailureReason _mapCode(String code) => switch (code) {
    'canceled' => VaultBiometricFailureReason.canceled,
    'invalidated' => VaultBiometricFailureReason.invalidated,
    'unavailable' => VaultBiometricFailureReason.unavailable,
    _ => VaultBiometricFailureReason.failed,
  };
}

/// The native biometric keystore instance.
final VaultBiometricKeystore vaultBiometricKeystore =
    MethodChannelVaultBiometricKeystore();
