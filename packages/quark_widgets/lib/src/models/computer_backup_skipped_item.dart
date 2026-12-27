import 'package:flutter/foundation.dart';

/// One file a computer's backup did not copy, as
/// `ComputerBackupSkippedDialog` lists it (#5574): where it is and why,
/// already worded by the caller.
@immutable
class ComputerBackupSkippedItem {
  /// Creates an item.
  const ComputerBackupSkippedItem({required this.path, required this.reason});

  /// Where the file is on the computer.
  final String path;

  /// Why it was not copied, in plain words.
  final String reason;

  /// The file's name, the last part of [path].
  String get name => path.split(RegExp(r'[/\\]')).last;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComputerBackupSkippedItem &&
          other.path == path &&
          other.reason == reason;

  @override
  int get hashCode => Object.hash(path, reason);
}
