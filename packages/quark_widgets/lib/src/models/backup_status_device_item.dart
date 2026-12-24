import 'package:flutter/foundation.dart';

/// Visual tone for one device's photo backup status (#3701).
enum BackupStatusTone {
  /// Every visible photo on the device is safely stored on the Quark.
  safe,

  /// A backup run is actively copying photos to the Quark.
  progress,

  /// Attention needed: pending items, unplugged drive, denied access, stale
  /// phone, or remote deletions on the Quark.
  warning,

  /// One or more items failed to back up and can be retried.
  error,

  /// Honest partial boundary such as limited photo access or iCloud-only items.
  info,

  /// Backup is off, offline check, or browser/computer that cannot check its
  /// local library.
  neutral,
}

/// Immutable display model for one phone or computer in `BackupStatusCard` and
/// `BackupStatusList` (#3701).
///
/// The app computes every sentence and fact string from live phone state or
/// server snapshots; the widget package only renders them.
@immutable
class BackupStatusDeviceItem {
  /// Creates a per-device backup status item.
  const BackupStatusDeviceItem({
    required this.id,
    required this.name,
    required this.headline,
    required this.tone,
    this.isThisDevice = false,
    this.detail,
    this.pendingLabel,
    this.facts = const [],
    this.canBackUpNow = false,
    this.canRetryAll = false,
    this.canChangeAccess = false,
  });

  /// Stable device identifier used in widget `ValueKey`s and callbacks.
  final String id;

  /// Display name such as `"Mom's iPhone"` or `"Pixel 8"`.
  final String name;

  /// Plain-English status headline such as
  /// `"All 4,212 photos on this phone are safe"` or
  /// `"38 not yet on your Quark"`.
  final String headline;

  /// Semantic tone controlling the card's accent color and leading indicator.
  final BackupStatusTone tone;

  /// Whether this entry represents the device running the app right now.
  final bool isThisDevice;

  /// Optional secondary explanation directly under [headline].
  final String? detail;

  /// Optional compact pending chip label such as `"38 not yet"`.
  final String? pendingLabel;

  /// Supporting fact lines shown below the headline and detail.
  final List<String> facts;

  /// Whether a **Back up now** action should be offered on this card.
  final bool canBackUpNow;

  /// Whether a **Retry all** action should be offered on this card.
  final bool canRetryAll;

  /// Whether a **Change which photos** action should be offered on this card.
  final bool canChangeAccess;
}
