import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/local_time_zone.dart';

/// #5387: the zone the Quark is told the household is in.
void main() {
  test('uses the platform zone when there is one', () {
    expect(
      timeZoneOrOffset('America/Denver', const Duration(hours: -7)),
      'America/Denver',
    );
  });

  test('falls back to a fixed-offset zone, counted the Etc way', () {
    expect(timeZoneOrOffset('', const Duration(hours: -8)), 'Etc/GMT+8');
    expect(timeZoneOrOffset('', const Duration(hours: 2)), 'Etc/GMT-2');
  });

  test('reads no offset, or one that is not whole hours, as UTC', () {
    expect(timeZoneOrOffset('', Duration.zero), 'UTC');
    expect(timeZoneOrOffset('', const Duration(hours: 5, minutes: 30)), 'UTC');
  });
}
