import 'package:flutter/foundation.dart';

/// One photo or video on a phone that is not on the Quark yet, as
/// `PhoneBackupPendingGrid` shows it (#4452): an id, its state already worded
/// by the caller, and whether that state is a failure.
@immutable
class PhoneBackupPendingItem {
  /// Creates an item.
  const PhoneBackupPendingItem({
    required this.id,
    required this.state,
    this.isFailed = false,
  });

  /// Stable and unique across the grid: the phone library's id for the
  /// item. The tile's key is built from it, and a retry hands it back.
  final String id;

  /// Where the item stands, in plain words: "Waiting", "Uploading", or why
  /// it failed.
  final String state;

  /// Whether the item failed, which paints [state] in the error color and
  /// makes a tap retry it.
  final bool isFailed;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhoneBackupPendingItem &&
          other.id == id &&
          other.state == state &&
          other.isFailed == isFailed;

  @override
  int get hashCode => Object.hash(id, state, isFailed);
}
