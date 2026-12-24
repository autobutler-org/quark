import 'dart:io' show Platform;

import 'package:flutter/services.dart';
import 'package:quark/services/vault_autofill_settings.dart';

/// Method-channel implementation of [VaultAutofillSettings] for Android (#3600).
///
/// iOS and desktop targets do not register this channel and report autofill
/// service selection as unsupported.
class MethodChannelVaultAutofillSettings implements VaultAutofillSettings {
  /// Creates a settings bridge over [channel]. Tests pass a custom channel and
  /// [isSupportedPlatform] predicate.
  MethodChannelVaultAutofillSettings({
    MethodChannel channel = defaultChannel,
    bool Function()? isSupportedPlatform,
  }) : _channel = channel,
       _isSupportedPlatform = isSupportedPlatform ?? (() => Platform.isAndroid);

  /// Platform channel shared with `VaultAutofillSettingsChannel.kt`.
  static const MethodChannel defaultChannel = MethodChannel(
    'org.autobutler/vault_autofill_settings',
  );

  final MethodChannel _channel;
  final bool Function() _isSupportedPlatform;

  @override
  Future<bool> isSupported() => _invokeBool('isSupported');

  @override
  Future<bool> isEnabled() => _invokeBool('isEnabled');

  @override
  Future<bool> openSettings() => _invokeBool('openSettings');

  Future<bool> _invokeBool(String method) async {
    if (!_isSupportedPlatform()) return false;
    try {
      return await _channel.invokeMethod<bool>(method) ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }
}

/// The native Android autofill settings instance.
final VaultAutofillSettings vaultAutofillSettings =
    MethodChannelVaultAutofillSettings();
