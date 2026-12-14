import 'package:flutter/foundation.dart';

/// A kind of notification, named as the Quark names it. It is what
/// `GET /notifications` sends and what an account's `disabledNotifications`
/// setting lists to turn one off.
enum NotificationType {
  /// This Quark has no completed snapshot backup on record.
  backupDue('backup_due'),

  /// The last completed snapshot backup is old enough to be stale.
  backupStale('backup_stale'),

  /// A camera card with photos not yet imported is plugged into the Quark
  /// (#4186).
  cameraCard('camera_card'),

  /// The Quark's own check of a backup drive found its newest backup damaged
  /// (#4447).
  backupCheckFailed('backup_check_failed');

  const NotificationType(this.wire);

  /// The type as the API spells it.
  final String wire;

  /// The type the API spells [wire], or null for one this app does not know,
  /// such as a type a newer Quark added.
  static NotificationType? tryParse(Object? wire) {
    for (final type in values) {
      if (type.wire == wire) return type;
    }
    return null;
  }
}

/// One thing the Quark has to tell this account, from
/// `GET /api/v0/notifications`. It carries no title or body: the app writes
/// the copy from [type].
@immutable
class AppNotification {
  /// Creates a notification.
  const AppNotification({
    required this.type,
    required this.link,
    this.lastBackupAt,
    this.deviceSerial = '',
    this.photos = 0,
    this.videos = 0,
    this.checkedAt,
  });

  /// What kind of notification this is.
  final NotificationType type;

  /// The app route to open when the notification is tapped.
  final String link;

  /// When the last snapshot backup completed. Only
  /// [NotificationType.backupStale] carries it.
  final DateTime? lastBackupAt;

  /// The camera card's serial for [NotificationType.cameraCard], which also
  /// carries the [photos] and [videos] the card holds, and the backup
  /// drive's for [NotificationType.backupCheckFailed].
  final String deviceSerial;

  /// How many photos the camera card holds.
  final int photos;

  /// How many videos the camera card holds.
  final int videos;

  /// When the failed check ran. Only [NotificationType.backupCheckFailed]
  /// carries it.
  final DateTime? checkedAt;

  /// The notification in [json], or null when its type is one this app does
  /// not know or it has no link, so a newer Quark's entry is skipped rather
  /// than breaking the list.
  static AppNotification? tryFromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final type = NotificationType.tryParse(json['type']);
    final link = json['link'];
    final lastBackupAt = json['lastBackupAt'];
    final checkedAt = json['checkedAt'];
    if (type == null || link is! String || link.isEmpty) return null;
    return AppNotification(
      type: type,
      link: link,
      lastBackupAt: lastBackupAt is String
          ? DateTime.tryParse(lastBackupAt)
          : null,
      deviceSerial: json['deviceSerial'] as String? ?? '',
      photos: (json['photos'] as num?)?.toInt() ?? 0,
      videos: (json['videos'] as num?)?.toInt() ?? 0,
      checkedAt: checkedAt is String ? DateTime.tryParse(checkedAt) : null,
    );
  }
}
