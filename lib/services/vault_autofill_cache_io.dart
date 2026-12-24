// cspell:ignore assetlinks
import 'dart:io' show Directory, File, Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_biometric_keystore_io.dart';
import 'package:quark/utils/backup_exclusion.dart' as backup_exclusion;

/// Native file-backed [VaultAutofillCacheStore] for iOS and Android (#3596).
///
/// Resolves the platform directory through the `org.autobutler/vault_keystore`
/// channel: the `group.org.autobutler.quark` App Group container on iOS
/// (excluded from iCloud/device backup with
/// `completeUntilFirstUserAuthentication`) and `Context.noBackupFilesDir` on
/// Android. Desktop targets (Linux, macOS, Windows) do not register the mobile
/// channel and store nothing.
///
/// Writes happen through a sibling `.tmp` file followed by an atomic rename so
/// a native autofill reader never observes a partial file. Never logs cache
/// contents.
class NativeVaultAutofillCacheStore implements VaultAutofillCacheStore {
  /// Creates a store. Tests inject [directory] (or a mock [channel] and
  /// [isSupportedPlatform]) and [excludeFromBackup].
  NativeVaultAutofillCacheStore({
    Future<String?> Function({bool create})? directory,
    Future<void> Function(String path)? excludeFromBackup,
    MethodChannel channel = MethodChannelVaultBiometricKeystore.defaultChannel,
    bool Function()? isSupportedPlatform,
  }) : _customDirectory = directory,
       _excludeFromBackup =
           excludeFromBackup ?? backup_exclusion.excludeFromBackup,
       _channel = channel,
       _isSupportedPlatform =
           isSupportedPlatform ?? (() => Platform.isIOS || Platform.isAndroid);

  final Future<String?> Function({bool create})? _customDirectory;
  final Future<void> Function(String path) _excludeFromBackup;
  final MethodChannel _channel;
  final bool Function() _isSupportedPlatform;

  Future<String?> _resolveDirectory({required bool create}) async {
    if (_customDirectory != null) {
      return _customDirectory(create: create);
    }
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
    } on PlatformException catch (e) {
      debugPrint(
        '[vault_autofill_cache_io.dart] directory resolution failed: ${e.code}',
      );
      return null;
    }
  }

  @override
  Future<void> write(String accountKey, String contents) async {
    final name = VaultAutofillCache.fileName(accountKey);
    final dirPath = await _resolveDirectory(create: true);
    if (dirPath == null) return;

    final directory = await Directory(dirPath).create(recursive: true);
    await _excludeFromBackup(directory.path);

    final targetPath = '${directory.path}/$name';
    final temp = File('$targetPath.tmp');
    await temp.writeAsString(contents, flush: true);
    await temp.rename(targetPath);

    final entries = await directory.list().toList();
    for (final entity in entries) {
      if (entity is! File) continue;
      final fileName = entity.uri.pathSegments.last;
      // Remove stale ciphertext snapshots (and temp files) from other accounts
      // while leaving native autofill sidecars such as pending-app-links.json
      // and assetlinks-cache.json intact until clear() wipes the directory.
      if (fileName != name && fileName.startsWith('acct_')) {
        try {
          await entity.delete();
        } catch (_) {
          // Best-effort cleanup of previous account's file.
        }
      }
    }
  }

  @override
  Future<String?> read(String accountKey) async {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) return null;
    final dirPath = await _resolveDirectory(create: false);
    if (dirPath == null) return null;
    final file = File('$dirPath/${VaultAutofillCache.fileName(accountKey)}');
    if (!await file.exists()) return null;
    try {
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> delete(String accountKey) async {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) return;
    final dirPath = await _resolveDirectory(create: false);
    if (dirPath == null) return;
    final name = VaultAutofillCache.fileName(accountKey);
    for (final path in ['$dirPath/$name', '$dirPath/$name.tmp']) {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    }
  }

  @override
  Future<void> clear() async {
    final dirPath = await _resolveDirectory(create: false);
    if (dirPath == null) return;
    final directory = Directory(dirPath);
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  }
}

/// The native autofill cache store instance.
final VaultAutofillCacheStore vaultAutofillCacheStore =
    NativeVaultAutofillCacheStore();
