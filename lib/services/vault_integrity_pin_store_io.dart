import 'dart:convert';
import 'dart:io'
    show
        Directory,
        File,
        FileSystemEntity,
        FileSystemEntityType,
        FileSystemException,
        Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_biometric_keystore_io.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:quark/utils/mac_keychain.dart';

/// Native implementation of [VaultIntegrityPinStore] (#3617, #3703, #6035).
///
/// - On iOS and Android, stores the 65-byte non-secret head pin through the
///   `org.autobutler/vault_keystore` channel in a non-biometric, device-only
///   slot (`org.autobutler.quark.vault_head` on iOS Keychain; AES-256-GCM
///   wrapped in `noBackupFilesDir/vault-head/` on Android, API 24+).
/// - On macOS, Windows, and Linux desktop, stores base64 in
///   [FlutterSecureStorage], falling back to an atomic `.tmp`-then-rename file
///   under `getApplicationSupportDirectory()/vault-head/` on headless Linux
///   desktops without a system keyring.
class NativeVaultIntegrityPinStore implements VaultIntegrityPinStore {
  /// Creates a native pin store. Tests inject [channel], [isMobilePlatform],
  /// [secureStorage], or [fallbackDirectory].
  NativeVaultIntegrityPinStore({
    MethodChannel channel = MethodChannelVaultBiometricKeystore.defaultChannel,
    bool Function()? isMobilePlatform,
    FlutterSecureStorage? secureStorage,
    Future<Directory?> Function()? fallbackDirectory,
  }) : _channel = channel,
       _isMobilePlatform =
           isMobilePlatform ?? (() => Platform.isIOS || Platform.isAndroid),
       _secureStorage =
           secureStorage ?? const FlutterSecureStorage(mOptions: macKeychain),
       _fallbackDirectory = fallbackDirectory ?? _defaultFallbackDirectory;

  static const String _storageKeyPrefix = 'vault_head_';
  static const String _fallbackDirName = 'vault-head';

  final MethodChannel _channel;
  final bool Function() _isMobilePlatform;
  final FlutterSecureStorage _secureStorage;
  final Future<Directory?> Function() _fallbackDirectory;

  @override
  Future<VaultIntegrityPinReadResult> read(String accountKey) async {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) {
      return const VaultIntegrityPinCorrupt();
    }
    if (_isMobilePlatform()) {
      try {
        final raw = await _channel.invokeMethod<Uint8List>('readHead', {
          'accountKey': accountKey,
        });
        if (raw == null) return const VaultIntegrityPinAbsent();
        final decoded = VaultIntegrityPin.decode(raw);
        if (decoded == null) return const VaultIntegrityPinCorrupt();
        return VaultIntegrityPinPresent(decoded);
      } on MissingPluginException {
        return const VaultIntegrityPinStorageError();
      } on PlatformException catch (e) {
        debugPrint(
          '[vault_integrity_pin_store_io.dart] readHead failed: ${e.code}',
        );
        if (e.code == 'corrupt') {
          return const VaultIntegrityPinCorrupt();
        }
        return const VaultIntegrityPinStorageError();
      }
    }

    String? encoded;
    var secureStorageAvailable = false;
    try {
      encoded = await _secureStorage.read(key: '$_storageKeyPrefix$accountKey');
      secureStorageAvailable = true;
    } catch (_) {
      // Fall through to app-support file fallback on headless desktops.
    }

    if (secureStorageAvailable && encoded != null && encoded.isNotEmpty) {
      try {
        final decoded = VaultIntegrityPin.decode(base64Decode(encoded));
        if (decoded == null) return const VaultIntegrityPinCorrupt();
        return VaultIntegrityPinPresent(decoded);
      } on FormatException {
        return const VaultIntegrityPinCorrupt();
      }
    }

    return _readFallbackFile(
      accountKey,
      secureStorageAvailable: secureStorageAvailable,
    );
  }

  @override
  Future<void> write(String accountKey, VaultIntegrityPin pin) async {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) {
      throw ArgumentError.value(accountKey, 'accountKey', 'invalid key');
    }
    final bytes = pin.encode();
    if (_isMobilePlatform()) {
      try {
        await _channel.invokeMethod<void>('writeHead', {
          'accountKey': accountKey,
          'head': bytes,
        });
        return;
      } on MissingPluginException catch (e) {
        throw VaultIntegrityPinStorageException(
          'vault_keystore channel unavailable: ${e.message}',
        );
      } on PlatformException catch (e) {
        debugPrint(
          '[vault_integrity_pin_store_io.dart] writeHead failed: ${e.code}',
        );
        throw VaultIntegrityPinStorageException('writeHead failed (${e.code})');
      }
    }

    try {
      await _secureStorage.write(
        key: '$_storageKeyPrefix$accountKey',
        value: base64Encode(bytes),
      );
      await _deleteFallbackFile(accountKey);
      return;
    } catch (_) {
      // Fall back to atomic app-support file when no desktop keyring exists.
    }
    await _writeFallbackFile(accountKey, bytes);
  }

  @override
  Future<void> delete(String accountKey) async {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) return;
    if (_isMobilePlatform()) {
      try {
        await _channel.invokeMethod<void>('deleteHead', {
          'accountKey': accountKey,
        });
      } on MissingPluginException {
        // Nothing to delete.
      } on PlatformException catch (e) {
        debugPrint(
          '[vault_integrity_pin_store_io.dart] deleteHead failed: ${e.code}',
        );
      }
      return;
    }

    try {
      await _secureStorage.delete(key: '$_storageKeyPrefix$accountKey');
    } catch (_) {
      // Best-effort keyring cleanup.
    }
    await _deleteFallbackFile(accountKey);
  }

  @override
  Future<void> deleteAll() async {
    if (_isMobilePlatform()) {
      try {
        await _channel.invokeMethod<void>('deleteAllHeads');
      } on MissingPluginException {
        // Nothing to delete.
      } on PlatformException catch (e) {
        debugPrint(
          '[vault_integrity_pin_store_io.dart] deleteAllHeads failed: ${e.code}',
        );
      }
      return;
    }

    try {
      final all = await _secureStorage.readAll();
      for (final key in all.keys) {
        if (key.startsWith(_storageKeyPrefix)) {
          await _secureStorage.delete(key: key);
        }
      }
    } catch (_) {
      // Best-effort keyring cleanup.
    }
    final dir = await _fallbackDirectory();
    if (dir != null && await dir.exists()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {
        // Best-effort cleanup.
      }
    }
  }

  Future<VaultIntegrityPinReadResult> _readFallbackFile(
    String accountKey, {
    required bool secureStorageAvailable,
  }) async {
    final dir = await _fallbackDirectory();
    if (dir == null) {
      return secureStorageAvailable
          ? const VaultIntegrityPinAbsent()
          : const VaultIntegrityPinStorageError();
    }
    final file = File('${dir.path}/$accountKey.bin');
    final FileSystemEntityType entityType;
    try {
      entityType = await FileSystemEntity.type(file.path);
    } on FileSystemException {
      return const VaultIntegrityPinStorageError();
    }
    if (entityType == FileSystemEntityType.notFound) {
      return const VaultIntegrityPinAbsent();
    }
    if (entityType != FileSystemEntityType.file) {
      return const VaultIntegrityPinCorrupt();
    }
    final Uint8List rawBytes;
    try {
      rawBytes = await file.readAsBytes();
    } on FileSystemException {
      return const VaultIntegrityPinStorageError();
    }
    final decoded = VaultIntegrityPin.decode(rawBytes);
    if (decoded == null) return const VaultIntegrityPinCorrupt();
    return VaultIntegrityPinPresent(decoded);
  }

  Future<void> _writeFallbackFile(String accountKey, Uint8List bytes) async {
    final dir = await _fallbackDirectory();
    if (dir == null) {
      throw const VaultIntegrityPinStorageException(
        'vault head fallback directory unavailable',
      );
    }
    try {
      await dir.create(recursive: true);
      final targetPath = '${dir.path}/$accountKey.bin';
      final temp = File('$targetPath.tmp');
      await temp.writeAsBytes(bytes, flush: true);
      await temp.rename(targetPath);
    } catch (e) {
      throw VaultIntegrityPinStorageException(
        'vault head fallback write failed: ${e.runtimeType}',
      );
    }
  }

  Future<void> _deleteFallbackFile(String accountKey) async {
    final dir = await _fallbackDirectory();
    if (dir == null) return;
    for (final suffix in const ['', '.tmp']) {
      final file = File('${dir.path}/$accountKey.bin$suffix');
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } catch (_) {
        // Best-effort cleanup.
      }
    }
  }

  static Future<Directory?> _defaultFallbackDirectory() async {
    try {
      final support = await getApplicationSupportDirectory();
      return Directory('${support.path}/$_fallbackDirName');
    } catch (_) {
      return null;
    }
  }
}

/// The native vault head-pin store instance.
final VaultIntegrityPinStore vaultIntegrityPinStore =
    NativeVaultIntegrityPinStore();
