import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/utils/local_time_zone.dart';

import '../support/platform_channels.dart';

/// #3732: iOS and Android send the device's IANA zone, asked of the platform
/// over the app's own channel, so the Quark steps a phone's events in it.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    test('${platform.name} sends the zone the platform reports', () async {
      mockTimeZone(zone: 'America/Los_Angeles', platform: platform);

      expect(await localTimeZoneName(), 'America/Los_Angeles');
    });
  }

  test('a platform that cannot say sends no zone', () async {
    mockTimeZone(
      error: PlatformException(code: 'unavailable'),
      platform: TargetPlatform.android,
    );

    expect(await localTimeZoneName(), '');
  });

  test('desktop, which has no channel, sends no zone', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    expect(await localTimeZoneName(), '');
  });
}
