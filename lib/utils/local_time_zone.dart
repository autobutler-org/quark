import 'package:quark/utils/local_time_zone_io.dart'
    if (dart.library.js_interop) 'package:quark/utils/local_time_zone_web.dart';

/// The IANA name of the device's time zone, such as `America/Los_Angeles`, or
/// an empty string where the platform does not say.
///
/// A browser knows it. iOS and Android report it over the app's own platform
/// channel (#3732); desktop sends an empty name. The Quark records it with each
/// event and steps the event's occurrences in it, today when a repeating event
/// is moved. An event saved with an empty name, as every phone's was before
/// #3732, is stepped in UTC.
Future<String> localTimeZoneName() => localTimeZoneNamePlatform();

/// The zone the Quark is told the household is in, for something it does at a
/// chosen hour: the off-site copy's night and automatic updates (#5931).
Future<String> householdTimeZone() async =>
    timeZoneOrOffset(await localTimeZoneName(), DateTime.now().timeZoneOffset);

/// [name] when the platform gave one. Desktop gives none (see
/// [localTimeZoneName]), so there it is the fixed-offset zone for [offset],
/// which is right until the clocks change and then an hour off. An offset that
/// is not whole hours has no such zone and reads as UTC.
String timeZoneOrOffset(String name, Duration offset) {
  if (name.isNotEmpty) return name;
  final hours = offset.inHours;
  if (offset != Duration(hours: hours) || hours == 0) return 'UTC';
  // The Etc zones count the other way: Etc/GMT+8 is eight hours behind UTC.
  return 'Etc/GMT${hours > 0 ? '-' : '+'}${hours.abs()}';
}
