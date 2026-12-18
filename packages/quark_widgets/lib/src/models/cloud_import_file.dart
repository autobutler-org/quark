import 'package:flutter/foundation.dart';

/// One `.zip` archive queued for upload in `QuarkCloudImportWizard` (#904).
///
/// The package owns this immutable view model so the wizard displays queued
/// files and fires removal callbacks without importing app upload classes.
@immutable
class CloudImportFile {
  /// Creates a queued archive entry.
  const CloudImportFile({required this.id, required this.name, this.sizeBytes});

  /// Stable identifier for keys and removal callbacks.
  final String id;

  /// File name, such as `takeout-20261217T100000Z-001.zip`.
  final String name;

  /// File size in bytes, or null when the platform did not report it yet.
  final int? sizeBytes;

  /// Human-readable byte size using 1024-based units (B, KB, MB, GB, TB), or
  /// null when [sizeBytes] is unknown.
  String? get formattedSize =>
      sizeBytes == null ? null : formatCloudImportBytes(sizeBytes!);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CloudImportFile &&
          other.id == id &&
          other.name == name &&
          other.sizeBytes == sizeBytes;

  @override
  int get hashCode => Object.hash(id, name, sizeBytes);
}

/// Formats [bytes] with 1024-based units (B, KB, MB, GB, TB).
String formatCloudImportBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var i = 0;
  while (value >= 1024 && i < units.length - 1) {
    value /= 1024;
    i++;
  }
  final digits = i == 0 ? 0 : 1;
  return '${value.toStringAsFixed(digits)} ${units[i]}';
}
