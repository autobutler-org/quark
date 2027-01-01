import 'dart:convert';

import 'package:quark/services/vault_autofill_cache.dart';
import 'package:quark/services/vault_integrity.dart';
import 'package:quark/services/vault_integrity_pin_store.dart';
import 'package:web/web.dart' as web;

/// Best-effort browser `localStorage` implementation of
/// [VaultIntegrityPinStore] for the web app (#3617, #3703).
///
/// Catches honest bugs and out-of-band database restores; real protection
/// against a malicious Quark applies only to native apps and the browser
/// extension whose code the Quark does not serve.
class WebVaultIntegrityPinStore implements VaultIntegrityPinStore {
  /// Creates the web pin store.
  const WebVaultIntegrityPinStore();

  static const String _storageKeyPrefix = 'vault_head_';

  @override
  Future<VaultIntegrityPinReadResult> read(String accountKey) async {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) {
      return const VaultIntegrityPinCorrupt();
    }
    final String? encoded;
    try {
      encoded = web.window.localStorage.getItem(
        '$_storageKeyPrefix$accountKey',
      );
    } catch (_) {
      return const VaultIntegrityPinStorageError();
    }
    if (encoded == null || encoded.isEmpty) {
      return const VaultIntegrityPinAbsent();
    }
    try {
      final decoded = VaultIntegrityPin.decode(base64Decode(encoded));
      if (decoded == null) return const VaultIntegrityPinCorrupt();
      return VaultIntegrityPinPresent(decoded);
    } on FormatException {
      return const VaultIntegrityPinCorrupt();
    }
  }

  @override
  Future<void> write(String accountKey, VaultIntegrityPin pin) async {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) {
      throw ArgumentError.value(accountKey, 'accountKey', 'invalid key');
    }
    try {
      web.window.localStorage.setItem(
        '$_storageKeyPrefix$accountKey',
        base64Encode(pin.encode()),
      );
    } catch (_) {
      throw const VaultIntegrityPinStorageException(
        'localStorage write failed',
      );
    }
  }

  @override
  Future<void> delete(String accountKey) async {
    if (!VaultAutofillCache.isValidAccountKey(accountKey)) return;
    try {
      web.window.localStorage.removeItem('$_storageKeyPrefix$accountKey');
    } catch (_) {
      // Best-effort cleanup.
    }
  }

  @override
  Future<void> deleteAll() async {
    try {
      final storage = web.window.localStorage;
      final toRemove = <String>[];
      for (var i = 0; i < storage.length; i++) {
        final key = storage.key(i);
        if (key != null && key.startsWith(_storageKeyPrefix)) {
          toRemove.add(key);
        }
      }
      for (final key in toRemove) {
        storage.removeItem(key);
      }
    } catch (_) {
      // Best-effort cleanup.
    }
  }
}

/// The web vault head-pin store instance.
const VaultIntegrityPinStore vaultIntegrityPinStore =
    WebVaultIntegrityPinStore();
