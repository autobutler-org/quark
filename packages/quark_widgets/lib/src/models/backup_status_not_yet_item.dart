import 'package:flutter/foundation.dart';

/// Immutable display model for one photo or video that is not safely on the
/// Quark yet, shown in `BackupStatusNotYetList` (#3701).
///
/// Every [reason] is a plain-English phrase produced by the app (for example
/// `"Waiting for Wi-Fi"` or `"File changed since upload"`).
@immutable
class BackupStatusNotYetItem {
  /// Creates a not-yet item.
  const BackupStatusNotYetItem({
    required this.id,
    required this.title,
    required this.reason,
    this.libraryName,
    this.canRetry = true,
    this.isRetrying = false,
  });

  /// Stable item identifier used in widget `ValueKey`s and retry callbacks.
  final String id;

  /// Short display title for the photo or video (for example `"IMG_4812.HEIC"`).
  final String title;

  /// Plain-English reason this item is not yet safe on the Quark (for example
  /// `"Waiting for Wi-Fi"`, `"File changed since upload"`, or
  /// `"Deleted on your Quark"`).
  final String reason;

  /// Optional library or shared album name this item belongs to.
  final String? libraryName;

  /// Whether an inline **Retry** button should be shown for this item.
  final bool canRetry;

  /// Whether a retry is currently in flight for this item.
  final bool isRetrying;
}
