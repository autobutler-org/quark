import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/calendar_links.dart';

/// Platform-aware URIs for calendar places and phone numbers (#4823).
void main() {
  test('calendarPlaceUri builds geo on Android, Apple Maps on Apple, web '
      'elsewhere', () {
    expect(
      calendarPlaceUri(
        '123 Oak St',
        platform: TargetPlatform.android,
        isWeb: false,
      ),
      Uri.parse('geo:0,0?q=123+Oak+St'),
    );
    expect(
      calendarPlaceUri(
        '123 Oak St',
        platform: TargetPlatform.iOS,
        isWeb: false,
      ),
      Uri.parse('https://maps.apple.com/?q=123+Oak+St'),
    );
    expect(
      calendarPlaceUri(
        '123 Oak St',
        platform: TargetPlatform.macOS,
        isWeb: false,
      ),
      Uri.parse('https://maps.apple.com/?q=123+Oak+St'),
    );
    expect(
      calendarPlaceUri(
        '123 Oak St',
        platform: TargetPlatform.linux,
        isWeb: false,
      ),
      Uri.parse('https://www.google.com/maps/search/?api=1&query=123+Oak+St'),
    );
    expect(
      calendarPlaceUri(
        '123 Oak St',
        platform: TargetPlatform.android,
        isWeb: true,
      ),
      Uri.parse('https://www.google.com/maps/search/?api=1&query=123+Oak+St'),
    );
  });

  test('calendarPhoneUri builds a tel URI', () {
    expect(calendarPhoneUri('+15552345678'), Uri.parse('tel:+15552345678'));
    expect(calendarPhoneUri('5550199'), Uri.parse('tel:5550199'));
  });
}
