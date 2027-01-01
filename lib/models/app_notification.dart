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
  backupCheckFailed('backup_check_failed'),

  /// A backup drive holds a complete run and no admin has confirmed writing
  /// down the Backup Key (#6086).
  backupKeyUnconfirmed('backup_key_unconfirmed'),

  /// Opted-in feeds synced new entries (#3717).
  feedNewEntries('feed_new_entries'),

  /// A calendar event's reminder is due (#4843).
  calendarReminder('calendar_reminder'),

  /// This account is the Quark's only admin while someone else has used it
  /// for a week: name a second adult (#5223).
  oneAdmin('one_admin'),

  /// The off-site copy has stopped and needs a person (#5387).
  offsiteBackupFailed('offsite_backup_failed'),

  /// The off-site copy has not finished for a long time (#5387).
  offsiteBackupStale('offsite_backup_stale'),

  /// Other people commented on photos in an album this account owns or is a
  /// member of (#4182).
  photoComments('photo_comments'),

  /// Something was done to this account that it has not looked at yet in
  /// Settings › Account: an admin changed its role or its sharing, or how it
  /// signs in changed (#5448).
  accountActivity('account_activity'),

  /// Another admin changed who runs this Quark or shut an account out, and
  /// this admin has not looked at the activity log since (#5448).
  householdActivity('household_activity');

  const NotificationType(this.wire);

  /// The type as the API spells it.
  final String wire;

  /// Whether only admins can receive and configure this notification type.
  bool get adminOnly =>
      this != feedNewEntries &&
      this != calendarReminder &&
      this != photoComments &&
      this != accountActivity;

  /// All backup-related notification types managed by the single Backup alerts
  /// switch in Settings (#5469, #6086), preserving wire compatibility with the
  /// server keys.
  static const List<NotificationType> backupTypes = [
    backupDue,
    backupStale,
    backupCheckFailed,
    backupKeyUnconfirmed,
    offsiteBackupFailed,
    offsiteBackupStale,
  ];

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
/// `GET /api/v1/notifications`. It carries no title or body: the app writes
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
    this.entryCount = 0,
    this.feedCount = 0,
    this.feedId,
    this.feedName = '',
    this.digest = false,
    this.eventId,
    this.eventTitle = '',
    this.startsAt,
    this.allDay = false,
    this.failure = '',
    this.albumId,
    this.albumName = '',
    this.commentCount = 0,
    this.activityCount = 0,
    this.activityAction = '',
    this.activityActor = '',
    this.activityTarget = '',
  });

  /// What kind of notification this is.
  final NotificationType type;

  /// The app route to open when the notification is tapped.
  final String link;

  /// When the last snapshot backup completed, for
  /// [NotificationType.backupStale], or the last off-site copy, for
  /// [NotificationType.offsiteBackupStale].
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

  /// Number of new entries for [NotificationType.feedNewEntries].
  final int entryCount;

  /// Number of feeds included in [NotificationType.feedNewEntries].
  final int feedCount;

  /// Target feed ID when [NotificationType.feedNewEntries] summarizes one feed.
  final int? feedId;

  /// Target feed display name when [NotificationType.feedNewEntries] summarizes
  /// one feed.
  final String feedName;

  /// Whether this [NotificationType.feedNewEntries] summary is a digest.
  final bool digest;

  /// The calendar event a [NotificationType.calendarReminder] is for.
  final int? eventId;

  /// The title of the event a [NotificationType.calendarReminder] is for.
  final String eventTitle;

  /// When the due occurrence of a [NotificationType.calendarReminder]
  /// starts, in local time. An all-day one's is local midnight on its first
  /// date.
  final DateTime? startsAt;

  /// Whether the occurrence of a [NotificationType.calendarReminder] takes
  /// whole dates.
  final bool allDay;

  /// Why the off-site copy stopped, as the Quark names it. Only
  /// [NotificationType.offsiteBackupFailed] carries it, with [checkedAt] the
  /// time it failed.
  final String failure;

  /// The album a [NotificationType.photoComments] is about.
  final int? albumId;

  /// The name of the album a [NotificationType.photoComments] is about.
  final String albumName;

  /// How many comments in that album are new to this account. The comments
  /// themselves are never part of a notification.
  final int commentCount;

  /// How many audit events a [NotificationType.accountActivity] or
  /// [NotificationType.householdActivity] stands for.
  final int activityCount;

  /// What the newest of those events did, as the Quark names it.
  final String activityAction;

  /// The username of who did the newest of those events.
  final String activityActor;

  /// The username the newest event was done to. Only
  /// [NotificationType.householdActivity] carries it: an account's own
  /// activity is always about that account.
  final String activityTarget;

  /// The notification in [json], or null when its type is one this app does
  /// not know or it has no link, so a newer Quark's entry is skipped rather
  /// than breaking the list.
  static AppNotification? tryFromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final type = NotificationType.tryParse(json['type']);
    final link = json['link'];
    final lastBackupAt = json['lastBackupAt'];
    final checkedAt = json['checkedAt'];
    final rawFeedId = (json['feedId'] as num?)?.toInt();
    final rawEventId = (json['eventId'] as num?)?.toInt();
    final allDay = json['allDay'] == true;
    final rawStartsAt = json['startsAt'];
    final startsAt = rawStartsAt is String
        ? DateTime.tryParse(rawStartsAt)
        : null;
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
      entryCount: (json['entryCount'] as num?)?.toInt() ?? 0,
      feedCount: (json['feedCount'] as num?)?.toInt() ?? 0,
      feedId: rawFeedId != null && rawFeedId > 0 ? rawFeedId : null,
      feedName: json['feedName'] as String? ?? '',
      digest: json['digest'] as bool? ?? false,
      eventId: rawEventId != null && rawEventId > 0 ? rawEventId : null,
      eventTitle: json['eventTitle'] as String? ?? '',
      // An all-day date is sent as midnight UTC: it is that date here too.
      startsAt: startsAt == null
          ? null
          : allDay
          ? DateTime(startsAt.year, startsAt.month, startsAt.day)
          : startsAt.toLocal(),
      allDay: allDay,
      failure: json['failure'] as String? ?? '',
      albumId: (json['albumId'] as num?)?.toInt(),
      albumName: json['albumName'] as String? ?? '',
      commentCount: (json['commentCount'] as num?)?.toInt() ?? 0,
      activityCount: (json['activityCount'] as num?)?.toInt() ?? 0,
      activityAction: json['activityAction'] as String? ?? '',
      activityActor: json['activityActor'] as String? ?? '',
      activityTarget: json['activityTarget'] as String? ?? '',
    );
  }
}

/// What `GET /api/v1/notifications` answers: the account's [notifications]
/// and when the list next changes without an event saying so.
@immutable
class NotificationList {
  /// Creates a list of [notifications].
  const NotificationList(this.notifications, {this.refreshAt});

  /// The account's current notifications, leaving out any of a type this
  /// app does not know.
  final List<AppNotification> notifications;

  /// When to fetch the list again because a calendar reminder falls due or
  /// stops being due, or null when nothing is expected to change.
  final DateTime? refreshAt;
}

/// Daily local time window during which feed entry notifications are
/// suppressed (#3717).
@immutable
class NotificationQuietHours {
  /// Creates quiet hours preferences.
  const NotificationQuietHours({
    this.enabled = false,
    this.startMinute = defaultStartMinute,
    this.endMinute = defaultEndMinute,
    this.utcOffsetMinutes = 0,
  });

  /// Default start time: 22:00 (10:00 PM).
  static const int defaultStartMinute = 22 * 60;

  /// Default end time: 07:00 (7:00 AM).
  static const int defaultEndMinute = 7 * 60;

  /// Whether quiet hours suppression is turned on.
  final bool enabled;

  /// Minutes past local midnight (0..1439) when quiet hours start.
  final int startMinute;

  /// Minutes past local midnight (0..1439) when quiet hours end.
  final int endMinute;

  /// Signed offset from UTC in minutes (-720..840).
  final int utcOffsetMinutes;

  /// Parses quiet hours from `/api/v1/settings/me` JSON.
  factory NotificationQuietHours.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) {
      return const NotificationQuietHours();
    }
    final rawStart = (json['startMinute'] as num?)?.toInt();
    final rawEnd = (json['endMinute'] as num?)?.toInt();
    final rawOffset = (json['utcOffsetMinutes'] as num?)?.toInt();
    return NotificationQuietHours(
      enabled: json['enabled'] == true,
      startMinute: rawStart != null && rawStart >= 0 && rawStart < 1440
          ? rawStart
          : defaultStartMinute,
      endMinute: rawEnd != null && rawEnd >= 0 && rawEnd < 1440
          ? rawEnd
          : defaultEndMinute,
      utcOffsetMinutes:
          rawOffset != null && rawOffset >= -720 && rawOffset <= 840
          ? rawOffset
          : 0,
    );
  }

  /// Serializes quiet hours for `PUT /api/v1/settings/me`.
  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'startMinute': startMinute,
    'endMinute': endMinute,
    'utcOffsetMinutes': utcOffsetMinutes,
  };

  /// Returns a copy with updated fields.
  NotificationQuietHours copyWith({
    bool? enabled,
    int? startMinute,
    int? endMinute,
    int? utcOffsetMinutes,
  }) => NotificationQuietHours(
    enabled: enabled ?? this.enabled,
    startMinute: startMinute ?? this.startMinute,
    endMinute: endMinute ?? this.endMinute,
    utcOffsetMinutes: utcOffsetMinutes ?? this.utcOffsetMinutes,
  );

  @override
  bool operator ==(Object other) =>
      other is NotificationQuietHours &&
      other.enabled == enabled &&
      other.startMinute == startMinute &&
      other.endMinute == endMinute &&
      other.utcOffsetMinutes == utcOffsetMinutes;

  @override
  int get hashCode =>
      Object.hash(enabled, startMinute, endMinute, utcOffsetMinutes);
}
