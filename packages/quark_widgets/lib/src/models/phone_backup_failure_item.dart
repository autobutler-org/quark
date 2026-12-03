import 'package:flutter/foundation.dart';

/// One photo or video a phone could not back up, as
/// `PhoneBackupFailureList` lists it: an id, its file name, and why, already
/// worded by the caller.
@immutable
class PhoneBackupFailureItem {
  /// Creates a failure.
  const PhoneBackupFailureItem({
    required this.id,
    required this.name,
    required this.reason,
  });

  /// Stable and unique across the list: the phone library's id for the
  /// item. The row's keys are built from it, and Retry hands it back.
  final String id;

  /// The file name, or what the caller shows when there is none.
  final String name;

  /// Why it could not be backed up, in plain words.
  final String reason;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PhoneBackupFailureItem &&
          other.id == id &&
          other.name == name &&
          other.reason == reason;

  @override
  int get hashCode => Object.hash(id, name, reason);
}
