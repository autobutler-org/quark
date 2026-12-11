import 'package:flutter/foundation.dart';
import 'package:quark_widgets/quark_widgets.dart' show PhotoMediaType;

/// How many of the account's photos and videos are each kind of media, from
/// `GET /api/v0/photos/kinds` (#4178), for the Media types section of the
/// Photos sidebar.
@immutable
class PhotoMediaTypeCounts {
  /// Creates counts.
  const PhotoMediaTypeCounts({this.counts = const {}, this.pending = 0});

  /// No counts: no Quark, or none asked yet. The section draws nothing.
  static const empty = PhotoMediaTypeCounts();

  /// How many each kind holds. A kind the Quark did not send is zero.
  final Map<PhotoMediaType, int> counts;

  /// How many files the Quark has not read the headers of yet.
  final int pending;

  /// Reads the Quark's answer, skipping a kind this client does not know.
  factory PhotoMediaTypeCounts.fromJson(Map<String, dynamic> json) {
    final raw = json['counts'];
    return PhotoMediaTypeCounts(
      counts: {
        if (raw is Map<String, dynamic>)
          for (final MapEntry(:key, :value) in raw.entries)
            if (PhotoMediaType.byId(key) case final type? when value is int)
              type: value,
      },
      pending: json['pending'] is int ? json['pending'] as int : 0,
    );
  }
}
