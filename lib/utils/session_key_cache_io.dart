import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:quark/utils/sign_in_storage.dart';

/// Reads [key] from the native platform keystore ([signInStorage]), returning
/// null when absent or when the system keyring is unavailable (such as a
/// headless Linux desktop without Secret Service, #3148, #6119).
Future<String?> read(String key) async {
  try {
    return await signInStorage.read(key: key);
  } on PlatformException catch (e) {
    debugPrint('[session_key_cache_io.dart] Cannot read: ${e.code}');
    return null;
  } on MissingPluginException {
    return null;
  }
}

/// Writes [value] under [key] in the native platform keystore ([signInStorage]).
Future<void> write(String key, String value) async {
  try {
    await signInStorage.write(key: key, value: value);
  } on PlatformException catch (e) {
    debugPrint('[session_key_cache_io.dart] Cannot write: ${e.code}');
  } on MissingPluginException {
    // Plugin unavailable in bare Dart VM environments.
  }
}

/// Deletes [key] from the native platform keystore ([signInStorage]).
Future<void> delete(String key) async {
  try {
    await signInStorage.delete(key: key);
  } on PlatformException catch (e) {
    debugPrint('[session_key_cache_io.dart] Cannot delete: ${e.code}');
  } on MissingPluginException {
    // Plugin unavailable in bare Dart VM environments.
  }
}
