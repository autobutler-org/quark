import 'package:quark/models/trip.dart';

/// How a trip reads in the app (#4187): its title, and its dates and photo
/// count.
abstract final class TripText {
  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];

  /// The trip's name, else the place it went to, else its dates.
  static String title(Trip trip) => trip.name.isNotEmpty
      ? trip.name
      : trip.place.isNotEmpty
      ? trip.place
      : dates(trip);

  /// The dates and the count, such as "12–19 Jun 2025 · 340 photos".
  static String subtitle(Trip trip) =>
      '${dates(trip)} · ${trip.count} ${trip.count == 1 ? 'photo' : 'photos'}';

  /// The trip's days, as short as reads clearly: "12–19 Jun 2025",
  /// "28 Jun – 3 Jul 2025", "28 Dec 2024 – 3 Jan 2025". The capture dates
  /// are camera wall-clock times, so they are read as UTC, never moved.
  static String dates(Trip trip) {
    final a = trip.start.toUtc(), b = trip.end.toUtc();
    String day(DateTime d) => '${d.day} ${_months[d.month - 1]}';
    if (a.year != b.year) return '${day(a)} ${a.year} – ${day(b)} ${b.year}';
    if (a.month != b.month) return '${day(a)} – ${day(b)} ${b.year}';
    if (a.day != b.day) {
      return '${a.day}–${b.day} ${_months[b.month - 1]} ${b.year}';
    }
    return '${day(a)} ${a.year}';
  }

  /// What the trips view says about home: where it is, or the suggestion
  /// to confirm.
  static String home(TripsOverview overview) {
    final home = overview.home;
    final place = overview.homePlace;
    if (home != null) {
      final where = place.isNotEmpty
          ? 'near $place'
          : 'at ${home.lat.toStringAsFixed(4)}, ${home.lon.toStringAsFixed(4)}';
      return 'Home is $where. Photos taken more than '
          '${home.radiusKm.round()} km away make up your trips.';
    }
    if (overview.suggestedHome != null) {
      final where = place.isNotEmpty ? 'near $place' : 'in one place';
      return 'Most of your photos were taken $where. Is that home? '
          'Trips are the photos taken far from it.';
    }
    return 'Set where home is, and Quark groups the photos you took far '
        'from it into trips.';
  }
}
