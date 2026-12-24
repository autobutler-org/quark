import 'package:flutter/foundation.dart';

/// Visual state shown by `QuarkUpdatesStatusCard` and `QuarkUpdateActivityList`.
enum QuarkUpdateState {
  /// Quark is already running the latest version.
  upToDate,

  /// A newer version is downloaded and ready to finish installing when the
  /// device restarts.
  updateReady,

  /// Quark is checking for or downloading an update right now.
  installing,

  /// An update is waiting for uploads or other tasks to finish.
  deferred,

  /// The last update failed to start properly and Quark returned to the
  /// previous version.
  rolledBack,

  /// The last update attempt could not finish and will retry later.
  failed,

  /// No recent check yet, or automatic updates are turned off.
  idle,

  /// Automatic updates cannot be managed on this device.
  unavailable,
}

/// One quiet-time choice shown in `QuarkAutoUpdateSettingsCard`.
@immutable
class QuarkQuietHourOption {
  /// Creates a quiet-hour choice for [hour] (0–23) displayed as [label].
  const QuarkQuietHourOption({required this.hour, required this.label});

  /// Hour of the day in 24-hour local time (0–23).
  final int hour;

  /// Plain-language label shown in the picker, such as `"3:00 AM (Recommended)"`.
  final String label;
}

/// One recent update check or installation shown in `QuarkUpdateActivityList`.
@immutable
class QuarkUpdateActivityItem {
  /// Creates a recent update activity entry.
  const QuarkUpdateActivityItem({
    required this.id,
    required this.title,
    required this.statusLabel,
    required this.state,
    required this.timestampLabel,
    this.detail,
  });

  /// Stable numeric id used to build `ValueKey('update_activity_$id')`.
  final int id;

  /// Plain-language title such as `"Automatic update"` or `"Manual check"`.
  final String title;

  /// Short status label such as `"Finished"`, `"In progress"`, or `"Postponed"`.
  final String statusLabel;

  /// Semantic state controlling the row's icon and accent token.
  final QuarkUpdateState state;

  /// Human-readable date/time label for when the check ran.
  final String timestampLabel;

  /// Optional plain-language explanation of what happened.
  final String? detail;
}
