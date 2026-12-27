import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/mac_keychain.dart';

/// The plugin's default keychain on macOS refuses every read and write from an
/// app without a provisioning profile, so one store left on it breaks what it
/// keeps, sign-in included (#5669).
void main() {
  test('macOS uses the login keychain', () {
    expect(macKeychain.usesDataProtectionKeychain, isFalse);
  });

  test('every secure store in the app uses it', () {
    final constructor = RegExp(r'FlutterSecureStorage\(([^;]*);');
    final stores = [
      for (final file in Directory('lib').listSync(recursive: true))
        if (file is File && file.path.endsWith('.dart'))
          for (final match in constructor.allMatches(file.readAsStringSync()))
            (file.path, match[1]!),
    ];
    expect(stores, isNotEmpty);
    for (final (path, arguments) in stores) {
      expect(arguments, contains('mOptions: macKeychain'), reason: path);
    }
  });
}
