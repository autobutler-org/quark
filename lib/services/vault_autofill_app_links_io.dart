import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:quark/services/vault_autofill_app_links.dart';

/// Method-channel implementation of [VaultAutofillAppLinksStore] for Android
/// (#3601).
///
/// Communicates with `VaultAutofillAppLinksChannel.kt` over
/// `org.autobutler/vault_autofill_app_links`. Off Android, every method is a
/// no-op without touching the channel.
class MethodChannelVaultAutofillAppLinksStore
    implements VaultAutofillAppLinksStore {
  /// Creates a store over [channel]. Tests inject a custom channel and
  /// [isSupportedPlatform] predicate.
  MethodChannelVaultAutofillAppLinksStore({
    MethodChannel channel = defaultChannel,
    bool Function()? isSupportedPlatform,
  }) : _channel = channel,
       _isSupportedPlatform = isSupportedPlatform ?? (() => Platform.isAndroid);

  /// Platform channel shared with `VaultAutofillAppLinksChannel.kt`.
  static const MethodChannel defaultChannel = MethodChannel(
    'org.autobutler/vault_autofill_app_links',
  );

  final MethodChannel _channel;
  final bool Function() _isSupportedPlatform;

  @override
  Future<List<VaultPendingAndroidAppLink>> listPending(
    String accountKey,
  ) async {
    if (!_isSupportedPlatform() || accountKey.isEmpty) return const [];
    try {
      final raw = await _channel.invokeMethod<List<Object?>>('listPending', {
        'accountKey': accountKey,
      });
      if (raw == null) return const [];
      final links = <VaultPendingAndroidAppLink>[];
      for (final item in raw) {
        if (item is! Map) continue;
        final parsed = VaultPendingAndroidAppLink.fromChannelMap(item);
        if (parsed != null) links.add(parsed);
      }
      return links;
    } on MissingPluginException {
      return const [];
    } on PlatformException {
      return const [];
    }
  }

  @override
  Future<void> removePending({
    required String accountKey,
    required int itemId,
    required String packageName,
  }) async {
    if (!_isSupportedPlatform() || accountKey.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('removePending', {
        'accountKey': accountKey,
        'itemId': itemId,
        'packageName': packageName,
      });
    } on MissingPluginException {
      // Unsupported platform or test without channel.
    } on PlatformException {
      // Best-effort cleanup.
    }
  }

  @override
  Future<void> removePendingPackage({
    required String accountKey,
    required String packageName,
    int? itemId,
  }) async {
    if (!_isSupportedPlatform() || accountKey.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('removePendingPackage', {
        'accountKey': accountKey,
        'packageName': packageName,
        'itemId': ?itemId,
      });
    } on MissingPluginException {
      // Unsupported platform or test without channel.
    } on PlatformException {
      // Best-effort cleanup.
    }
  }

  @override
  Future<void> clearPendingForAccount(String accountKey) async {
    if (!_isSupportedPlatform() || accountKey.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('clearPendingForAccount', {
        'accountKey': accountKey,
      });
    } on MissingPluginException {
      // Unsupported platform or test without channel.
    } on PlatformException {
      // Best-effort cleanup.
    }
  }
}

/// The native Android pending app-links store instance.
final VaultAutofillAppLinksStore vaultAutofillAppLinksStore =
    MethodChannelVaultAutofillAppLinksStore();
