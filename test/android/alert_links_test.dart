import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// A release build ignores a link sent to the running app unless an intent
/// filter covers it. A debug build routes every link, so running the app in
/// debug does not show a missing one (#6018).
void main() {
  final filters = RegExp('<intent-filter>.*?</intent-filter>', dotAll: true)
      .allMatches(
        File('android/app/src/main/AndroidManifest.xml').readAsStringSync(),
      )
      .map((match) => match.group(0)!)
      .where((filter) => filter.contains('android:scheme="quark"'))
      .toList();

  // Alerts link to pages all over the app, so the filter names no path.
  final coversEveryPage = filters
      .where((filter) => !filter.contains('android:path'))
      .toList();

  test('a filter covers the link of every alert', () {
    expect(coversEveryPage, hasLength(1));
    expect(coversEveryPage.single, contains('android.intent.action.VIEW'));
    expect(coversEveryPage.single, contains('android:host="app"'));
  });

  test('websites and other apps cannot open those links', () {
    // cspell:ignore BROWSABLE
    // Android needs BROWSABLE for a link in a browser, and DEFAULT for one
    // another app opens without naming Quark.
    for (final filter in coversEveryPage) {
      expect(filter, isNot(contains('<category')));
    }
  });
}
