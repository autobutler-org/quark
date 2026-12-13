import 'package:quark/models/paginated_photos_response.dart';

/// One photo of the look-back, as `GET /api/v0/photos/look-back` sends it
/// (#3497): the photo, how many years back its week is, and whether it was
/// taken on this very day.
class LookBackPhoto {
  /// Creates the entry for [photo].
  const LookBackPhoto({
    required this.photo,
    required this.yearsAgo,
    this.sameDay = false,
  });

  /// Reads one entry of the endpoint's `photos`.
  factory LookBackPhoto.fromJson(Map<String, dynamic> json) => LookBackPhoto(
    photo: PhotoItem.fromJson(json),
    yearsAgo: json['yearsAgo'] as int? ?? 0,
    sameDay: json['sameDay'] as bool? ?? false,
  );

  /// The photo itself.
  final PhotoItem photo;

  /// How many years before this year it was taken: 1 for last year.
  final int yearsAgo;

  /// Whether it was taken on this calendar day rather than elsewhere in its
  /// week.
  final bool sameDay;

  /// Unique across the look-back: the photo's device and path.
  String get id => '${photo.serial}:${photo.relPath}';
}

/// The signed-in account's look-back: its photos from this day and this week
/// in earlier years, or nothing when it turned the look-back off.
class LookBackResponse {
  /// Creates a response.
  const LookBackResponse({
    required this.enabled,
    required this.photos,
    this.total = 0,
  });

  /// Reads the endpoint's JSON.
  factory LookBackResponse.fromJson(Map<String, dynamic> json) =>
      LookBackResponse(
        enabled: json['enabled'] as bool? ?? true,
        photos: [
          for (final photo in json['photos'] as List<dynamic>? ?? const [])
            if (photo is Map<String, dynamic>) LookBackPhoto.fromJson(photo),
        ],
        total: json['total'] as int? ?? 0,
      );

  /// False when the account turned the look-back off in Settings.
  final bool enabled;

  /// The photos, the most recent year first.
  final List<LookBackPhoto> photos;

  /// How many photos matched, the ones past the Quark's cap included.
  final int total;
}
