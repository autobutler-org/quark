import 'package:quark/models/duplicate_group.dart';

/// What merging [deleted] into [keep] carries onto [keep] (#4185), as the
/// sentence a delete confirmation says: "2 album memberships and a favorite
/// move to IMG_1.jpg." Only the signed-in account's own favorites and albums
/// count, and an album that already holds [keep] gains nothing. Null when
/// nothing is carried.
///
/// The duplicates page and the cleanup review (#3500) both merge a copy or a
/// burst frame into the one kept, and say so in the same words.
String? carrySummary(DuplicateCopy keep, Iterable<DuplicateCopy> deleted) {
  final albums = {
    for (final copy in deleted) ...copy.albumIds,
  }.difference(keep.albumIds.toSet()).length;
  final favorite = !keep.favorite && deleted.any((c) => c.favorite);
  final parts = [
    if (albums == 1) 'an album membership',
    if (albums > 1) '$albums album memberships',
    if (favorite) 'a favorite',
  ];
  if (parts.isEmpty) return null;
  final verb = albums > 1 || parts.length > 1 ? 'move' : 'moves';
  final name = keep.relPath.substring(keep.relPath.lastIndexOf('/') + 1);
  final sentence = '${parts.join(' and ')} $verb to $name';
  return '${sentence[0].toUpperCase()}${sentence.substring(1)}.';
}
