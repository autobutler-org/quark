import 'package:flutter/foundation.dart';

import 'backup_status_device_item.dart';

/// Immutable display model for one photo library or shared album in
/// `BackupStatusLibraryCard` and `BackupStatusList` (#3701).
///
/// The app computes every sentence and count from live phone state or server
/// summaries; the widget package only renders them.
@immutable
class BackupStatusLibraryItem {
  /// Creates a per-library backup status item.
  const BackupStatusLibraryItem({
    required this.id,
    required this.name,
    required this.kindLabel,
    required this.headline,
    required this.tone,
    this.detail,
    this.pendingLabel,
    this.selected = false,
  });

  /// Stable library identifier used in widget `ValueKey`s and callbacks
  /// (for example `"personal"`, `"shared_library"`, or `"album:12"`).
  final String id;

  /// Plain-English library or shared album name (for example
  /// `"Personal library"`, `"Shared library"`, or `"Family trip"`).
  final String name;

  /// Short category label such as `"Personal library"`, `"Shared library"`,
  /// `"Shared album"`, or `"Phone library"`.
  final String kindLabel;

  /// Plain-English status headline (for example `"All 3,120 photos are safe"`
  /// or `"12 not yet on your Quark"`).
  final String headline;

  /// Semantic tone controlling the card's accent color and leading icon.
  final BackupStatusTone tone;

  /// Optional secondary explanation underneath [headline] (for example
  /// `"Shared by bob"` or `"3,108 of 3,120 photos are safe."`).
  final String? detail;

  /// Optional compact pending badge such as `"12 not yet"`.
  final String? pendingLabel;

  /// Whether this library is currently selected to filter the not-yet list.
  final bool selected;
}
