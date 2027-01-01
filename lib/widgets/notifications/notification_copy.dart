import 'package:material_ui/material_ui.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/models/offsite_backup.dart';
import 'package:quark/utils/activity_text.dart';
import 'package:quark/utils/offsite_backup_text.dart';
import 'package:quark_widgets/quark_widgets.dart';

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
    NotificationType.backupKeyUnconfirmed => 'Write down your Backup Key',
    NotificationType.feedNewEntries => 'New feed articles',
    NotificationType.calendarReminder => 'Calendar reminder',
    NotificationType.oneAdmin => 'Name a second adult',
    NotificationType.offsiteBackupFailed =>
      'The copy away from home has stopped',
    NotificationType.offsiteBackupStale =>
      'The copy away from home is out of date',
    NotificationType.photoComments => 'New comments on photos',
    NotificationType.accountActivity => 'A change to your account',
    NotificationType.householdActivity => 'A change to who uses this Quark',
  };

  /// The name of the type's switch in Settings.
  String get settingTitle => switch (this) {
    NotificationType.backupDue => 'No backup yet',
    NotificationType.backupStale => 'Backup out of date',
    NotificationType.cameraCard => 'Camera card connected',
    NotificationType.backupCheckFailed => 'Backup failed its check',
    NotificationType.backupKeyUnconfirmed => 'Backup Key not written down',
    NotificationType.feedNewEntries => 'New feed articles',
    NotificationType.calendarReminder => 'Calendar reminders',
    NotificationType.oneAdmin => 'Only one admin',
    NotificationType.offsiteBackupFailed => 'Copy away from home stopped',
    NotificationType.offsiteBackupStale => 'Copy away from home out of date',
    NotificationType.photoComments => 'Comments on shared albums',
    NotificationType.accountActivity => 'Changes to my account',
    NotificationType.householdActivity => 'Changes to other accounts',
  };

  /// What the type's switch in Settings turns on.
  String get settingDescription => switch (this) {
    NotificationType.backupDue => 'When this Quark has never been backed up.',
    NotificationType.backupStale => 'When the last backup is out of date.',
    NotificationType.cameraCard =>
      'When a camera card with new photos is connected.',
    NotificationType.backupCheckFailed => 'When a backup fails verification.',
    NotificationType.backupKeyUnconfirmed =>
      'When a backup exists and the Backup Key has not been confirmed.',
    NotificationType.feedNewEntries => 'When opted-in feeds have new articles.',
    NotificationType.calendarReminder =>
      'When calendar event reminders are due.',
    NotificationType.oneAdmin => "When you're the only admin on this Quark.",
    NotificationType.offsiteBackupFailed =>
      'When offsite backup stops working.',
    NotificationType.offsiteBackupStale =>
      'When offsite backup is out of date.',
    NotificationType.photoComments =>
      'When someone comments on a shared album.',
    NotificationType.accountActivity =>
      'When an admin changes your account or sharing, or your password or '
          'recovery phrase changes.',
    NotificationType.householdActivity =>
      'When another admin makes someone an admin, or turns off or deletes '
          'an account.',
  };
}

/// The words for one [AppNotification] in the notification list.
extension AppNotificationCopy on AppNotification {
  /// The headline shown in the notification list, written for [now]: a
  /// calendar reminder reads "Dentist · starts in 15 min" or
  /// "Ada's recital · today".
  String headline(DateTime now) {
    final startsAt = this.startsAt;
    return switch (type) {
      NotificationType.feedNewEntries when digest => 'Feed digest',
      NotificationType.calendarReminder when startsAt != null =>
        '${eventTitle.trim().isEmpty ? type.title : eventTitle.trim()} · '
            '${calendarReminderLabel(startsAt: startsAt, allDay: allDay, now: now)}',
      _ => type.title,
    };
  }

  /// The sentence under the headline, with dates as [localizations] writes
  /// them.
  ///
  /// [self] is the signed-in username, so an activity notice says "you"
  /// where the event names this account.
  String body(MaterialLocalizations localizations, {String? self}) {
    final lastBackupAt = this.lastBackupAt;
    final checkedAt = this.checkedAt;
    final startsAt = this.startsAt;
    return switch (type) {
      NotificationType.backupDue => 'Never backed up. Open Storage to start.',
      NotificationType.backupStale when lastBackupAt != null =>
        'Last backup: ${localizations.formatShortDate(lastBackupAt.toLocal())}. '
            'Open Storage to back up.',
      NotificationType.backupStale =>
        'Backup is out of date. Open Storage to back up.',
      NotificationType.cameraCard =>
        '${cameraCardContents(photos: photos, videos: videos)} ready to import.',
      NotificationType.backupCheckFailed when checkedAt != null =>
        'Unreadable backup found on '
            '${localizations.formatShortDate(checkedAt.toLocal())}. '
            'Open Storage to back up again.',
      NotificationType.backupCheckFailed =>
        'Unreadable backup found. Open Storage to back up again.',
      NotificationType.backupKeyUnconfirmed =>
        'Your backup drives need the 16-word Backup Key on a new Quark. '
            'Open Storage to write it down.',
      NotificationType.feedNewEntries => feedEntriesSummary(
        entryCount: entryCount,
        feedCount: feedCount,
        feedName: feedName,
      ),
      NotificationType.calendarReminder when startsAt != null && allDay =>
        'All day, ${localizations.formatMediumDate(startsAt)}',
      NotificationType.calendarReminder when startsAt != null =>
        '${localizations.formatMediumDate(startsAt)} at '
            '${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(startsAt))}',
      NotificationType.calendarReminder => 'Open Calendar to view.',
      NotificationType.oneAdmin =>
        "You're the only admin. Add a second admin in People.",
      NotificationType.offsiteBackupFailed =>
        '${OffsiteBackupText.failureAdvice(OffsiteFailure.tryParse(failure))} '
            'Open Storage.',
      NotificationType.offsiteBackupStale when lastBackupAt != null =>
        'Last offsite copy: '
            '${localizations.formatShortDate(lastBackupAt.toLocal())}. '
            'Open Storage to copy now.',
      NotificationType.offsiteBackupStale =>
        'Offsite backup is out of date. Open Storage to copy now.',
      NotificationType.photoComments => photoCommentsSummary(
        commentCount: commentCount,
        albumName: albumName,
      ),
      NotificationType.accountActivity when activityCount > 1 =>
        '$activityCount changes were made to your account. Open Settings '
            'to see them.',
      NotificationType.accountActivity =>
        '${ActivityText.sentence(action: activityAction, actor: activityActor, target: self ?? '', self: self, own: true)} '
            'Open Settings to see it.',
      NotificationType.householdActivity when activityCount > 1 =>
        '$activityCount changes were made to other accounts. Open People '
            'to see them.',
      NotificationType.householdActivity =>
        '${ActivityText.sentence(action: activityAction, actor: activityActor, target: activityTarget, self: self)} '
            'Open People to see it.',
    };
  }
}

/// How soon a due calendar reminder's event is, as the Calendar page's
/// reminder bar says it ([CalendarReminders.dueLabel]) but mid-sentence:
/// "starts in 15 min", "today", "tomorrow", or the date.
String calendarReminderLabel({
  required DateTime startsAt,
  required bool allDay,
  required DateTime now,
}) {
  final label = CalendarReminders.dueLabel(
    CalendarEventItem(
      eventId: 0,
      title: '',
      start: startsAt,
      end: startsAt,
      allDay: allDay,
    ),
    now,
  );
  // A date ("Tue, Mar 10") keeps its capital; the rest are phrases.
  final isDate = allDay && !const {'Today', 'Tomorrow'}.contains(label);
  return isDate ? label : '${label[0].toLowerCase()}${label.substring(1)}';
}

/// "12 new articles in 4 feeds", "3 new articles in Tech Blog": summary copy
/// for [NotificationType.feedNewEntries], never including article titles.
String feedEntriesSummary({
  required int entryCount,
  required int feedCount,
  required String feedName,
}) {
  final articles = '$entryCount new article${entryCount == 1 ? '' : 's'}';
  if (feedCount <= 1) {
    final target = feedName.trim().isNotEmpty ? feedName.trim() : '1 feed';
    return '$articles in $target';
  }
  return '$articles in $feedCount feeds';
}

/// "3 new comments in Summer 2026": what a photo comments notification says.
/// It counts and names the album, and never repeats what anyone wrote.
String photoCommentsSummary({
  required int commentCount,
  required String albumName,
}) {
  final comments = commentCount == 1
      ? '1 new comment'
      : '$commentCount new comments';
  final album = albumName.trim();
  return album.isEmpty ? '$comments in a shared album' : '$comments in $album';
}

/// Formats a quiet-hours minute (0..1439) using [localizations].
String formatQuietMinute(int minute, MaterialLocalizations localizations) {
  final normalized = minute.clamp(0, 1439);
  return localizations.formatTimeOfDay(
    TimeOfDay(hour: normalized ~/ 60, minute: normalized % 60),
  );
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
