import 'package:quark/models/paginated_photos_response.dart';

/// Where an account lives, for finding its trips (#4187): a photo taken
/// further than [radiusKm] from [lat], [lon] was taken away from home.
class TripHome {
  /// Creates a home.
  const TripHome({required this.lat, required this.lon, this.radiusKm = 50});

  /// The home point, in degrees.
  final double lat;
  final double lon;

  /// How far from the point still counts as home.
  final double radiusKm;

  /// Reads a home from the Quark's JSON, or null for anything else.
  static TripHome? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final lat = json['lat'], lon = json['lon'], radius = json['radiusKm'];
    if (lat is! num || lon is! num) return null;
    return TripHome(
      lat: lat.toDouble(),
      lon: lon.toDouble(),
      radiusKm: radius is num ? radius.toDouble() : 50,
    );
  }

  /// The home as `tripHome` in the account's settings.
  Map<String, dynamic> toJson() => {
    'lat': lat,
    'lon': lon,
    'radiusKm': radiusKm,
  };
}

/// One trip the Quark found in the account's photos, as `GET /photos/trips`
/// reports it.
class Trip {
  /// Creates a trip.
  const Trip({
    required this.id,
    required this.start,
    required this.end,
    required this.count,
    required this.coverSerial,
    required this.coverRelPath,
    this.name = '',
    this.place = '',
    this.farthestKm = 0,
    this.hidden = false,
    this.photos = const [],
  });

  /// The day the trip started, YYYY-MM-DD, and how it is renamed or hidden.
  final String id;

  /// What the account named it, empty for no name.
  final String name;

  /// The nearest town to its cover photo, empty when none is near.
  final String place;

  /// The first and last capture dates.
  final DateTime start;
  final DateTime end;

  /// How many photos are on the trip.
  final int count;

  /// The photo that stands for the trip.
  final String coverSerial;
  final String coverRelPath;

  /// How far from home the trip went, in kilometers.
  final int farthestKm;

  /// Whether the account hid it.
  final bool hidden;

  /// The trip's photos, oldest first, filled in only by `GET
  /// /photos/trips/{id}`.
  final List<PhotoItem> photos;

  /// Reads a trip from the Quark's JSON.
  factory Trip.fromJson(Map<String, dynamic> json) {
    final cover = json['cover'] is Map<String, dynamic>
        ? json['cover'] as Map<String, dynamic>
        : const <String, dynamic>{};
    DateTime at(Object? seconds) => DateTime.fromMillisecondsSinceEpoch(
      (seconds is int ? seconds : 0) * 1000,
      isUtc: true,
    );
    return Trip(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      place: json['place'] as String? ?? '',
      start: at(json['start']),
      end: at(json['end']),
      count: json['count'] as int? ?? 0,
      coverSerial: cover['serial'] as String? ?? '',
      coverRelPath: cover['relPath'] as String? ?? '',
      farthestKm: json['farthestKm'] as int? ?? 0,
      hidden: json['hidden'] as bool? ?? false,
      photos: [
        for (final p in json['photos'] as List<dynamic>? ?? const [])
          if (p is Map<String, dynamic>) PhotoItem.fromJson(p),
      ],
    );
  }
}

/// An account's trips and the home they are measured from.
class TripsOverview {
  /// Creates an overview.
  const TripsOverview({
    required this.enabled,
    this.home,
    this.suggestedHome,
    this.homePlace = '',
    this.trips = const [],
  });

  /// False when the account's photo map is off: there are no trips.
  final bool enabled;

  /// The home the account set, or null.
  final TripHome? home;

  /// Where most photos were taken, offered while [home] is null.
  final TripHome? suggestedHome;

  /// The town nearest [home], or else [suggestedHome], or empty.
  final String homePlace;

  /// The trips, newest first, hidden ones included.
  final List<Trip> trips;

  /// Reads the overview from the Quark's JSON.
  factory TripsOverview.fromJson(Map<String, dynamic> json) => TripsOverview(
    enabled: json['enabled'] as bool? ?? false,
    home: TripHome.fromJson(json['home']),
    suggestedHome: TripHome.fromJson(json['suggestedHome']),
    homePlace: json['homePlace'] as String? ?? '',
    trips: [
      for (final t in json['trips'] as List<dynamic>? ?? const [])
        if (t is Map<String, dynamic>) Trip.fromJson(t),
    ],
  );
}
