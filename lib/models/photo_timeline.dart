/// The photo library's months, as `GET /api/v0/photos/timeline` counts them
/// (#4494): one entry per month, in the order the photos listing pages the
/// same library, so the photo at offset n of the listing is in the month
/// these counts place n in.
class PhotoTimelineResponse {
  /// Creates a timeline of [months] holding [total] photos.
  const PhotoTimelineResponse({
    required this.months,
    required this.total,
    this.pendingDates = 0,
  });

  /// Reads the endpoint's JSON.
  factory PhotoTimelineResponse.fromJson(Map<String, dynamic> json) =>
      PhotoTimelineResponse(
        months: [
          for (final month in json['months'] as List<dynamic>? ?? const [])
            (
              year: (month as Map<String, dynamic>)['year'] as int? ?? 0,
              month: month['month'] as int? ?? 1,
              count: month['count'] as int? ?? 0,
            ),
        ],
        total: json['total'] as int? ?? 0,
        pendingDates: json['pendingDates'] as int? ?? 0,
      );

  /// Each month with how many photos it holds, in the listing's order.
  final List<({int year, int month, int count})> months;

  /// How many photos the library holds: the sum of the counts.
  final int total;

  /// How many photos the Quark has still to read a capture date for, under
  /// the date-taken sort. They count under their date added until it has.
  final int pendingDates;
}
