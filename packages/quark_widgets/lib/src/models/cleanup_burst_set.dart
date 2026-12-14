import 'package:flutter/foundation.dart';

import 'duplicate_photo_item.dart';

/// One burst in the cleanup review (#3500), for `CleanupReviewList`: frames
/// taken a moment apart that look alike, decided on as one set.
@immutable
class CleanupBurstSet {
  /// Creates a burst of [frames].
  const CleanupBurstSet({required this.id, required this.frames});

  /// Stable within one list, and the suffix of the set's key.
  final String id;

  /// The frames, two or more, the one shown first leading. Their ids are
  /// unique across the whole review, and what selection is matched on.
  final List<DuplicatePhotoItem> frames;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CleanupBurstSet &&
          other.id == id &&
          listEquals(other.frames, frames);

  @override
  int get hashCode => Object.hash(id, Object.hashAll(frames));
}
