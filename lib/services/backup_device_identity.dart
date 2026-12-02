import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Who this device is in the Quark's backup record (#3569): an id made up on
/// first use and kept in the app's preferences, and the platform name the
/// record files it under.
///
/// The id names an install, not a person or a piece of hardware. Clearing the
/// app's data, or a private browser window, starts a new one.
class BackupDeviceIdentity {
  const BackupDeviceIdentity._();

  static const _key = 'photo_backup_device_id';
  static const _alphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';

  /// This device's id, made up and stored the first time it is asked for.
  static Future<String> id() async {
    final prefs = await SharedPreferences.getInstance();
    final stored = prefs.getString(_key);
    if (stored != null && stored.isNotEmpty) return stored;
    final random = Random.secure();
    final id = [
      for (var i = 0; i < 24; i++) _alphabet[random.nextInt(_alphabet.length)],
    ].join();
    await prefs.setString(_key, id);
    return id;
  }

  /// This device's platform, as the backup record names it.
  static String get platform => kIsWeb
      ? 'web'
      : switch (defaultTargetPlatform) {
          TargetPlatform.android => 'android',
          TargetPlatform.iOS => 'ios',
          TargetPlatform.macOS => 'macos',
          TargetPlatform.windows => 'windows',
          TargetPlatform.linux || TargetPlatform.fuchsia => 'linux',
        };
}
