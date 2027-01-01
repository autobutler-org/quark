import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:quark/services/vault_autofill_quicktype.dart';

/// Method-channel implementation of [VaultAutofillQuickTypeStore] for iOS
/// (#3599).
///
/// Android and desktop targets do not register this channel, report
/// [isSupported] as `false`, and never invoke the channel.
class MethodChannelVaultAutofillQuickTypeStore
    implements VaultAutofillQuickTypeStore {
  /// Creates a store over [channel]. Tests pass a custom channel and
  /// [isSupportedPlatform] predicate.
  MethodChannelVaultAutofillQuickTypeStore({
    MethodChannel channel = defaultChannel,
    bool Function()? isSupportedPlatform,
  }) : _channel = channel,
       _isSupportedPlatform = isSupportedPlatform ?? (() => Platform.isIOS);

  /// Platform channel shared with `ios/Runner/VaultAutofillQuickTypeChannel.swift`.
  static const MethodChannel defaultChannel = MethodChannel(
    'org.autobutler/vault_autofill_quicktype',
  );

  final MethodChannel _channel;
  final bool Function() _isSupportedPlatform;

  @override
  bool get isSupported => _isSupportedPlatform();

  @override
  Future<bool> isExtensionAvailable() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('isExtensionAvailable') ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> isProviderEnabled() async {
    if (!isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('isProviderEnabled') ?? false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Future<bool> replaceIdentities(
    List<VaultAutofillQuickTypeIdentity> identities,
  ) async {
    if (!isSupported) return false;
    final stored = await _channel.invokeMethod<bool>('replaceIdentities', {
      'identities': [
        for (final identity in identities) identity.toChannelMap(),
      ],
    });
    return stored ?? false;
  }

  @override
  Future<void> removeAllIdentities() async {
    if (!isSupported) return;
    await _channel.invokeMethod<void>('removeAllIdentities');
  }
}

/// The native iOS QuickType identity store instance.
final VaultAutofillQuickTypeStore vaultAutofillQuickTypeStore =
    MethodChannelVaultAutofillQuickTypeStore();
