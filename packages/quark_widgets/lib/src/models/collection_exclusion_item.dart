import 'package:flutter/foundation.dart';

/// A photo taken out of a rule-based collection by hand, as
/// `CollectionExclusionList` shows it.
@immutable
class CollectionExclusionItem {
  /// Creates the item.
  const CollectionExclusionItem({
    required this.id,
    required this.name,
    this.folder = '',
  });

  /// What callbacks name the photo by, and the key suffix.
  final String id;

  /// The file's name.
  final String name;

  /// The folder it is in, shown beneath [name]; empty shows none.
  final String folder;

  @override
  bool operator ==(Object other) =>
      other is CollectionExclusionItem &&
      other.id == id &&
      other.name == name &&
      other.folder == folder;

  @override
  int get hashCode => Object.hash(id, name, folder);
}
