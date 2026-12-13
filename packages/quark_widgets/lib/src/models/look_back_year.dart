import 'package:flutter/foundation.dart';

import 'photo_item.dart';

/// One earlier year in a look-back: how many years ago it was and the photos
/// taken around this calendar day that year.
///
/// A list of these, the most recent year first, is what `LookBackStrip`
/// draws.
@immutable
class LookBackYear {
  /// Creates the year [yearsAgo] years back holding [photos].
  const LookBackYear({required this.yearsAgo, required this.photos})
    : assert(yearsAgo > 0, 'a look-back year is an earlier year');

  /// How many years before this year it was: 1 for last year.
  final int yearsAgo;

  /// The photos taken around this calendar day that year, in the order to
  /// show them.
  final List<PhotoItem> photos;

  /// How a reader says it: "1 year ago", "3 years ago".
  String get label => yearsAgo == 1 ? '1 year ago' : '$yearsAgo years ago';

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LookBackYear &&
          other.yearsAgo == yearsAgo &&
          listEquals(other.photos, photos);

  @override
  int get hashCode => Object.hash(yearsAgo, Object.hashAll(photos));
}
