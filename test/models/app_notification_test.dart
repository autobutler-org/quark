import 'package:flutter_test/flutter_test.dart';
import 'package:quark/models/app_notification.dart';

/// #2493: what `GET /notifications` sends, read into the app's model.
void main() {
  test('reads a backup_due entry, which has no lastBackupAt', () {
    final notification = AppNotification.tryFromJson({
      'type': 'backup_due',
      'link': '/admin/storage',
    });
    expect(notification?.type, NotificationType.backupDue);
    expect(notification?.link, '/admin/storage');
    expect(notification?.lastBackupAt, isNull);
  });

  test('reads a backup_stale entry with when the last backup finished', () {
    final notification = AppNotification.tryFromJson({
      'type': 'backup_stale',
      'link': '/admin/storage',
      'lastBackupAt': '2026-09-01T10:00:00Z',
    });
    expect(notification?.type, NotificationType.backupStale);
    expect(notification?.lastBackupAt, DateTime.utc(2026, 9, 1, 10));
  });

  test('reads a camera_card entry with the card and what it holds', () {
    final notification = AppNotification.tryFromJson({
      'type': 'camera_card',
      'link': '/admin/storage',
      'deviceSerial': 'CARD01',
      'photos': 214,
      'videos': 6,
    });
    expect(notification?.type, NotificationType.cameraCard);
    expect(notification?.deviceSerial, 'CARD01');
    expect(notification?.photos, 214);
    expect(notification?.videos, 6);
  });

  test('reads a backup_check_failed entry with the drive and when', () {
    final notification = AppNotification.tryFromJson({
      'type': 'backup_check_failed',
      'link': '/admin/storage',
      'deviceSerial': 'USB-1',
      'checkedAt': '2026-12-08T03:00:00Z',
    });
    expect(notification?.type, NotificationType.backupCheckFailed);
    expect(notification?.deviceSerial, 'USB-1');
    expect(notification?.checkedAt, DateTime.utc(2026, 12, 8, 3));
  });

  test('reads an account_activity entry with its count and newest event', () {
    final notification = AppNotification.tryFromJson({
      'type': 'account_activity',
      'link': '/settings/account',
      'activityCount': 2,
      'activityAction': 'account.disabled',
      'activityActor': 'alex',
    });
    expect(notification?.type, NotificationType.accountActivity);
    expect(notification?.activityCount, 2);
    expect(notification?.activityAction, 'account.disabled');
    expect(notification?.activityActor, 'alex');
    expect(notification?.activityTarget, '');
    expect(NotificationType.accountActivity.adminOnly, isFalse);
  });

  test('reads a household_activity entry, which names who it was done to', () {
    final notification = AppNotification.tryFromJson({
      'type': 'household_activity',
      'link': '/settings/people',
      'activityCount': 1,
      'activityAction': 'account.deleted',
      'activityActor': 'alex',
      'activityTarget': 'sam',
    });
    expect(notification?.type, NotificationType.householdActivity);
    expect(notification?.activityTarget, 'sam');
    expect(NotificationType.householdActivity.adminOnly, isTrue);
  });

  test('skips a type this app does not know', () {
    expect(
      AppNotification.tryFromJson({'type': 'parcel_arrived', 'link': '/x'}),
      isNull,
    );
  });

  test('skips an entry with no link, or that is not an object', () {
    expect(AppNotification.tryFromJson({'type': 'backup_due'}), isNull);
    expect(
      AppNotification.tryFromJson({'type': 'backup_due', 'link': ''}),
      isNull,
    );
    expect(AppNotification.tryFromJson('backup_due'), isNull);
  });

  test('reads a single-feed and digest feed_new_entries entry', () {
    final single = AppNotification.tryFromJson({
      'type': 'feed_new_entries',
      'link': '/feeds?feedId=42',
      'entryCount': 3,
      'feedCount': 1,
      'feedId': 42,
      'feedName': 'Tech Blog',
      'digest': false,
    });
    expect(single?.type, NotificationType.feedNewEntries);
    expect(single?.link, '/feeds?feedId=42');
    expect(single?.entryCount, 3);
    expect(single?.feedCount, 1);
    expect(single?.feedId, 42);
    expect(single?.feedName, 'Tech Blog');
    expect(single?.digest, isFalse);

    final digest = AppNotification.tryFromJson({
      'type': 'feed_new_entries',
      'link': '/feeds',
      'entryCount': 12,
      'feedCount': 4,
      'digest': true,
    });
    expect(digest?.type, NotificationType.feedNewEntries);
    expect(digest?.link, '/feeds');
    expect(digest?.entryCount, 12);
    expect(digest?.feedCount, 4);
    expect(digest?.feedId, isNull);
    expect(digest?.feedName, '');
    expect(digest?.digest, isTrue);
  });

  test(
    'every type round-trips through its wire name and reports adminOnly',
    () {
      for (final type in NotificationType.values) {
        expect(NotificationType.tryParse(type.wire), type);
        expect(
          type.adminOnly,
          type != NotificationType.feedNewEntries &&
              type != NotificationType.calendarReminder &&
              type != NotificationType.photoComments &&
              type != NotificationType.accountActivity,
        );
      }
      expect(NotificationType.tryParse('nope'), isNull);
      expect(NotificationType.tryParse(null), isNull);
    },
  );

  test('NotificationQuietHours parses, serializes, and defaults safely', () {
    const empty = NotificationQuietHours();
    expect(empty.enabled, isFalse);
    expect(empty.startMinute, NotificationQuietHours.defaultStartMinute);
    expect(empty.endMinute, NotificationQuietHours.defaultEndMinute);

    final parsed = NotificationQuietHours.fromJson({
      'enabled': true,
      'startMinute': 1320,
      'endMinute': 420,
      'utcOffsetMinutes': -300,
    });
    expect(parsed.enabled, isTrue);
    expect(parsed.startMinute, 1320);
    expect(parsed.endMinute, 420);
    expect(parsed.utcOffsetMinutes, -300);
    expect(NotificationQuietHours.fromJson(parsed.toJson()), parsed);

    final clamped = NotificationQuietHours.fromJson({
      'enabled': true,
      'startMinute': 9999,
      'endMinute': -5,
      'utcOffsetMinutes': 1000,
    });
    expect(clamped.startMinute, NotificationQuietHours.defaultStartMinute);
    expect(clamped.endMinute, NotificationQuietHours.defaultEndMinute);
    expect(clamped.utcOffsetMinutes, 0);
  });

  test('reads a one_admin entry, which opens Settings > People', () {
    final notification = AppNotification.tryFromJson({
      'type': 'one_admin',
      'link': '/settings/people',
    });
    expect(notification?.type, NotificationType.oneAdmin);
    expect(notification?.link, '/settings/people');
    expect(NotificationType.oneAdmin.adminOnly, isTrue);
  });

  test('reads the off-site copy entries, which are for admins (#5387)', () {
    final failed = AppNotification.tryFromJson({
      'type': 'offsite_backup_failed',
      'link': '/admin/storage',
      'failure': 'sign-in',
      'checkedAt': '2026-12-03T02:00:00Z',
    });
    expect(failed?.type, NotificationType.offsiteBackupFailed);
    expect(failed?.failure, 'sign-in');
    expect(failed?.checkedAt, DateTime.utc(2026, 12, 3, 2));

    final stale = AppNotification.tryFromJson({
      'type': 'offsite_backup_stale',
      'link': '/admin/storage',
      'lastBackupAt': '2026-11-01T03:00:00Z',
    });
    expect(stale?.type, NotificationType.offsiteBackupStale);
    expect(stale?.lastBackupAt, DateTime.utc(2026, 11, 1, 3));
    expect(NotificationType.offsiteBackupFailed.adminOnly, isTrue);
    expect(NotificationType.offsiteBackupStale.adminOnly, isTrue);
  });

  test('reads a photo_comments entry, which any account can get', () {
    final notification = AppNotification.tryFromJson({
      'type': 'photo_comments',
      'link': '/photos?album=7',
      'albumId': 7,
      'albumName': 'Summer 2026',
      'commentCount': 3,
    });
    expect(notification?.type, NotificationType.photoComments);
    expect(notification?.albumId, 7);
    expect(notification?.albumName, 'Summer 2026');
    expect(notification?.commentCount, 3);
    expect(NotificationType.photoComments.adminOnly, isFalse);
  });
}
