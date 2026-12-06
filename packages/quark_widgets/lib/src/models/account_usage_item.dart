import 'package:flutter/foundation.dart';

import 'media_usage_item.dart';

/// The space one account's photos and videos take, drive by drive, as
/// `PhotoStorageSummary` shows it to an admin (#4189).
@immutable
class AccountUsageItem {
  /// Creates the usage of the account [name].
  const AccountUsageItem({
    required this.id,
    required this.name,
    required this.drives,
  });

  /// Stable and unique among the accounts, and what keys are built from.
  final String id;

  /// The account's name, or a phrase such as "No owner" for folders nobody
  /// owns.
  final String name;

  /// The account's usage on each drive that holds any.
  final List<MediaUsageItem> drives;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AccountUsageItem &&
          other.id == id &&
          other.name == name &&
          listEquals(other.drives, drives);

  @override
  int get hashCode => Object.hash(id, name, Object.hashAll(drives));
}
