import 'package:flutter/foundation.dart';

/// One drive a backup holds, in the caller's words, as
/// `DriveRestoreConfirmation` lists it.
@immutable
class DriveRestoreFolderItem {
  /// Creates a drive's row.
  const DriveRestoreFolderItem({
    required this.name,
    required this.size,
    this.attached = true,
  });

  /// The drive's name, as "Built-in storage" or "Photos".
  final String name;

  /// How much the backup holds of it, as "1.2 GB".
  final String size;

  /// Whether that drive is plugged into this Quark. False marks its files as
  /// needing somewhere else to go.
  final bool attached;
}
