/// Helpers for showing and writing a photo's capture date in the zone it
/// was taken in (#4174).
class PhotoDates {
  PhotoDates._();

  /// The time zones offered when correcting a date, minutes east of UTC:
  /// every whole hour from UTC-12 to UTC+14, and the half and three-quarter
  /// hours places use.
  static const List<int> offsets = [
    -720, -660, -600, -570, -540, -480, -420, -360, -300, -240, -210, -180, //
    -120, -60, 0, 60, 120, 180, 210, 240, 270, 300, 330, 345, 360, 390, //
    420, 480, 525, 540, 570, 600, 630, 660, 720, 765, 780, 825, 840,
  ];

  /// The clock time [instant] showed where it was taken: its fields are the
  /// wall clock in [offsetMinutes], or in this device's zone when that is
  /// unknown.
  static DateTime wallClock(DateTime instant, int? offsetMinutes) {
    if (offsetMinutes == null) return instant.toLocal();
    final shifted = instant.toUtc().add(Duration(minutes: offsetMinutes));
    return DateTime(
      shifted.year,
      shifted.month,
      shifted.day,
      shifted.hour,
      shifted.minute,
      shifted.second,
    );
  }

  /// "UTC", "UTC+1", "UTC-3:30".
  static String offsetLabel(int offsetMinutes) {
    if (offsetMinutes == 0) return 'UTC';
    final sign = offsetMinutes < 0 ? '-' : '+';
    final abs = offsetMinutes.abs();
    final minutes = abs % 60;
    return 'UTC$sign${abs ~/ 60}'
        '${minutes == 0 ? '' : ':${minutes.toString().padLeft(2, '0')}'}';
  }

  /// [wallClock]'s fields as RFC 3339 with [offsetMinutes] as its zone:
  /// "1994-07-01T12:00:00+02:00".
  static String rfc3339(DateTime wallClock, int offsetMinutes) {
    String two(int v) => v.toString().padLeft(2, '0');
    final sign = offsetMinutes < 0 ? '-' : '+';
    final abs = offsetMinutes.abs();
    return '${wallClock.year.toString().padLeft(4, '0')}-${two(wallClock.month)}'
        '-${two(wallClock.day)}T${two(wallClock.hour)}:${two(wallClock.minute)}'
        ':${two(wallClock.second)}$sign${two(abs ~/ 60)}:${two(abs % 60)}';
  }

  /// This device's zone at [at], minutes east of UTC, rounded to an offset
  /// [offsets] lists: where a correction starts when the photo's is unknown.
  static int deviceOffset(DateTime at) {
    final minutes = at.toLocal().timeZoneOffset.inMinutes;
    return offsets.reduce(
      (a, b) => (a - minutes).abs() <= (b - minutes).abs() ? a : b,
    );
  }
}
