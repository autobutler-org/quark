import 'package:flutter/foundation.dart';

/// One folder a computer backs up, as `ComputerBackupPanel` lists it (#5574):
/// its name, where it is, and what is wrong with it, already worded by the
/// caller.
@immutable
class ComputerBackupFolderItem {
  /// Creates a folder.
  const ComputerBackupFolderItem({
    required this.id,
    required this.name,
    required this.path,
    this.note,
    this.canChooseAgain = false,
  });

  /// Stable and unique across the list. The row's keys are built from it, and
  /// Remove hands it back.
  final String id;

  /// The folder's name, such as `Documents`.
  final String name;

  /// Where the folder is on the computer.
  final String path;

  /// What the person should know about it, such as that it can't be found.
  /// Null when it was read without trouble.
  final String? note;

  /// Whether the folder can't be opened until the person chooses it once more,
  /// which the row then offers.
  final bool canChooseAgain;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ComputerBackupFolderItem &&
          other.id == id &&
          other.name == name &&
          other.path == path &&
          other.note == note &&
          other.canChooseAgain == canChooseAgain;

  @override
  int get hashCode => Object.hash(id, name, path, note, canChooseAgain);
}
