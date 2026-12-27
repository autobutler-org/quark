/// Where this device keeps its sign-ins and its remote-access pairing: the
/// platform's secure storage.
///
/// iOS runs the long photo backup mostly overnight, with the phone locked, so
/// on an iPhone these items can be read any time after the first unlock since
/// a restart (#5602). Until then nothing here can be read, and they never
/// leave the device in a backup. The vault keeps its own storage, which this
/// does not touch.
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:quark/utils/mac_keychain.dart';

/// The storage every sign-in item is read from and written to. A read also
/// finds an item an earlier version stored as readable only while unlocked.
const FlutterSecureStorage signInStorage = FlutterSecureStorage(
  iOptions: IOSOptions(
    accessibility: KeychainAccessibility.first_unlock_this_device,
  ),
  mOptions: macKeychain,
);

/// The level versions before #5602 wrote at.
const FlutterSecureStorage _unlockedOnly = FlutterSecureStorage(
  mOptions: macKeychain,
);

/// Moves the items at [keys] to the level [signInStorage] writes at, and
/// returns whether every one that exists is there now.
///
/// The plugin moves an item by deleting it and adding it again, so when the
/// new level refuses one it is put back at the old level. Nothing may write
/// to [keys] while this runs.
Future<bool> moveSignInItems(Iterable<String> keys) async {
  var moved = true;
  for (final key in keys) {
    try {
      final value = await signInStorage.read(key: key);
      if (value == null) continue;
      try {
        await signInStorage.write(key: key, value: value);
      } on PlatformException {
        await _unlockedOnly.write(key: key, value: value);
        rethrow;
      }
    } on PlatformException catch (e) {
      debugPrint('[sign_in_storage.dart] An item was not moved: $e');
      moved = false;
    }
  }
  return moved;
}
