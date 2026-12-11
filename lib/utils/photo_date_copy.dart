import 'package:quark/models/photo_date.dart';

/// The words that say what a date change did (#4174).
abstract final class PhotoDateCopy {
  /// What a change across a selection did: how many photos moved, and how
  /// many had no date to move.
  static String done(PhotoDatesResult result) {
    final changed = result.changed;
    final moved = switch (changed) {
      0 => 'No dates changed',
      1 => 'Changed the date of 1 photo',
      _ => 'Changed the date of $changed photos',
    };
    final skipped = result.skipped;
    if (skipped == 0) return moved;
    return '$moved. ${skipped == 1 ? '1 photo has' : '$skipped photos have'} '
        'no date to change';
  }
}
