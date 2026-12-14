import 'package:material_ui/material_ui.dart';
import 'package:quark/models/app_notification.dart';

/// The words for each [NotificationType], in the one place the notification
/// list and the Settings switches both read them. The Quark sends a type and
/// no text, so the copy is the app's.
extension NotificationTypeCopy on NotificationType {
  /// The notification's headline in the list.
  String get title => switch (this) {
    NotificationType.backupDue => 'Back up this Quark',
    NotificationType.backupStale => 'Your backup is out of date',
    NotificationType.cameraCard => 'Camera card connected',
    NotificationType.backupCheckFailed => 'A backup failed its check',
  };

  /// The name of the type's switch in Settings.
  String get settingTitle => switch (this) {
    NotificationType.backupDue => 'No backup yet',
    NotificationType.backupStale => 'Backup out of date',
    NotificationType.cameraCard => 'Camera card connected',
    NotificationType.backupCheckFailed => 'Backup failed its check',
  };

  /// What the type's switch in Settings turns on.
  String get settingDescription => switch (this) {
    NotificationType.backupDue =>
      'Remind me while this Quark has never been backed up.',
    NotificationType.backupStale =>
      'Remind me when the last backup is getting old.',
    NotificationType.cameraCard =>
      'Tell me when a camera card with new photos is plugged in.',
    NotificationType.backupCheckFailed =>
      'Tell me when the Quark finds a damaged backup.',
  };
}

/// The words for one [AppNotification] in the notification list.
extension AppNotificationCopy on AppNotification {
  /// The sentence under the headline, with dates as [localizations] writes
  /// them.
  String body(MaterialLocalizations localizations) {
    final lastBackupAt = this.lastBackupAt;
    final checkedAt = this.checkedAt;
    return switch (type) {
      NotificationType.backupDue =>
        'This Quark has never been backed up. Open Storage to start a backup.',
      NotificationType.backupStale when lastBackupAt != null =>
        'The last backup finished on '
            '${localizations.formatShortDate(lastBackupAt.toLocal())}. '
            'Open Storage to run another.',
      NotificationType.backupStale =>
        'The last backup is getting old. Open Storage to run another.',
      NotificationType.cameraCard =>
        'It holds ${cameraCardContents(photos: photos, videos: videos)}. '
            'Open Storage to import them.',
      NotificationType.backupCheckFailed when checkedAt != null =>
        'On ${localizations.formatShortDate(checkedAt.toLocal())}, the Quark '
            'found a backup it could not read. It no longer counts as a '
            'copy. Open Storage to back up again.',
      NotificationType.backupCheckFailed =>
        'The Quark found a backup it could not read. It no longer counts as '
            'a copy. Open Storage to back up again.',
    };
  }
}

/// "214 photos and 6 videos", "1 photo", "3 videos": what a camera card
/// holds, as the notification and the import dialog say it.
String cameraCardContents({required int photos, required int videos}) {
  String count(int n, String one) => '$n $one${n == 1 ? '' : 's'}';
  return [
    if (photos > 0 || videos == 0) count(photos, 'photo'),
    if (videos > 0) count(videos, 'video'),
  ].join(' and ');
}
