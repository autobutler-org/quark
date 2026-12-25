import 'package:flutter_test/flutter_test.dart';
import 'package:quark/services/offsite_backup_service.dart';

/// #5387: the zone the Quark is told the household's night is in.
void main() {
  test('uses the platform zone when there is one', () {
    expect(
      offsiteTimeZone('America/Denver', const Duration(hours: -7)),
      'America/Denver',
    );
  });

  test('falls back to a fixed-offset zone, counted the Etc way', () {
    expect(offsiteTimeZone('', const Duration(hours: -8)), 'Etc/GMT+8');
    expect(offsiteTimeZone('', const Duration(hours: 2)), 'Etc/GMT-2');
  });

  test('reads no offset, or one that is not whole hours, as UTC', () {
    expect(offsiteTimeZone('', Duration.zero), 'UTC');
    expect(offsiteTimeZone('', const Duration(hours: 5, minutes: 30)), 'UTC');
  });
}
