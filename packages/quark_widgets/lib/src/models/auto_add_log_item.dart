import 'package:flutter/foundation.dart';

/// A photo an album's auto-add rule put in it, as `AutoAddLogList` shows it.
@immutable
class AutoAddLogItem {
  /// Creates the item.
  const AutoAddLogItem({
    required this.id,
    required this.name,
    required this.addedAt,
    this.folder = '',
  });

  /// What the row's key names the photo by.
  final String id;

  /// The file's name.
  final String name;

  /// When the rule added it.
  final DateTime addedAt;

  /// The folder it is in; empty shows none.
  final String folder;

  @override
  bool operator ==(Object other) =>
      other is AutoAddLogItem &&
      other.id == id &&
      other.name == name &&
      other.addedAt == addedAt &&
      other.folder == folder;

  @override
  int get hashCode => Object.hash(id, name, addedAt, folder);
}
