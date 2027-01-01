import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A phone's camera opens a scanned `quark://app/...` code in the app only when
/// a BROWSABLE intent filter names its path, and a release build ignores a
/// link to the running app that no filter covers (#6018). Every QR code the
/// app or the web app shows has its path here (#2345, #4450, #5660, #6091).
void main() {
  // cspell:ignore BROWSABLE
  final browsable = RegExp('<intent-filter>.*?</intent-filter>', dotAll: true)
      .allMatches(
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
      )
      .map((match) => match.group(0)!)
      .where(
        (filter) =>
            filter.contains('android:scheme="quark"') &&
            filter.contains('android.intent.category.BROWSABLE'),
      )
      .toList();

  test('one filter opens scanned codes', () {
    expect(browsable, hasLength(1));
    expect(browsable.single, contains('android.intent.action.VIEW'));
    expect(browsable.single, contains('android.intent.category.DEFAULT'));
  });

  for (final path in [
    '/add-quark',
    '/invite',
    '/settings/network',
    '/connect',
  ]) {
    test('it covers $path', () {
      expect(
        browsable.single,
        contains(
          'android:scheme="quark"\n'
          '                    android:host="app"\n'
          '                    android:path="$path"',
        ),
      );
    });
  }
}
