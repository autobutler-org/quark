import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// Builds a maps search [Uri] for [place] on [platform] (#4823).
///
/// Android uses `geo:` so the phone hands the search to whichever maps app the
/// user chose; iOS and macOS use Apple Maps; the web and other desktops open a
/// browser maps search. No geocoding or embedded map is used.
Uri calendarPlaceUri(
  String place, {
  TargetPlatform? platform,
  bool isWeb = kIsWeb,
}) {
  if (isWeb) return calendarPlaceFallbackUri(place);
  final target = platform ?? defaultTargetPlatform;
  return switch (target) {
    TargetPlatform.android => Uri(
      scheme: 'geo',
      path: '0,0',
      queryParameters: {'q': place},
    ),
    TargetPlatform.iOS ||
    TargetPlatform.macOS => Uri.https('maps.apple.com', '/', {'q': place}),
    _ => calendarPlaceFallbackUri(place),
  };
}

/// Web maps search [Uri] for [place], used on desktop/web and as a fallback
/// when an Android device has no `geo:` handler installed.
Uri calendarPlaceFallbackUri(String place) =>
    Uri.https('www.google.com', '/maps/search/', {'api': '1', 'query': place});

/// Builds a `tel:` [Uri] for a normalized phone [number].
Uri calendarPhoneUri(String number) => Uri(scheme: 'tel', path: number);
