import 'package:material_ui/material_ui.dart';
import 'package:quark/models/app_notification.dart';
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
    NotificationType.feedNewEntries => 'New feed articles',
    NotificationType.calendarReminder => 'Calendar reminder',
    NotificationType.oneAdmin => 'Name a second adult',
  };

  /// The name of the type's switch in Settings.
  String get settingTitle => switch (this) {
    NotificationType.backupDue => 'No backup yet',
    NotificationType.backupStale => 'Backup out of date',
    NotificationType.cameraCard => 'Camera card connected',
    NotificationType.backupCheckFailed => 'Backup failed its check',
    NotificationType.feedNewEntries => 'New feed articles',
    NotificationType.calendarReminder => 'Calendar reminders',
    NotificationType.oneAdmin => 'Only one admin',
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
    NotificationType.feedNewEntries =>
      'Notify me when opted-in feeds have new articles.',
    NotificationType.calendarReminder =>
      'Remind me of my calendar events when their reminders are due.',
    NotificationType.oneAdmin =>
      "Remind me while I'm the only person who can look after this Quark.",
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
  String body(MaterialLocalizations localizations) {
    final lastBackupAt = this.lastBackupAt;
    final checkedAt = this.checkedAt;
    final startsAt = this.startsAt;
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
      NotificationType.calendarReminder => 'Open the calendar to see it.',
      NotificationType.oneAdmin =>
        "You're the only person who can look after this Quark. Choose "
            'someone who could take over.',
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
