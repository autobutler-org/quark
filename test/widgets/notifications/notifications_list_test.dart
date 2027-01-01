import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/notifications/notifications_list.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

const _due = AppNotification(
  type: NotificationType.backupDue,
  link: '/admin/storage',
);

/// #2493: the notification list's loading, failed, empty and filled states.
void main() {
  const dueTile = ValueKey('notification_tile_backup_due');
  const retry = ValueKey('notifications_retry');

  NotificationsController build(
    Future<List<AppNotification>> Function() listNotifications, {
    Future<void> Function({int? feedId})? dismissFeedNotifications,
  }) {
    final controller = NotificationsController(
      listNotifications: () async =>
          NotificationList(await listNotifications()),
      readDisabled: () async => {},
      saveEnabled: (_, _) async => {},
      dismissFeedNotifications: dismissFeedNotifications ?? ({feedId}) async {},
      events: () => const Stream<FileEvent>.empty(),
      session: () => ValueNotifier('token'),
    );
    addTearDown(controller.dispose);
    return controller;
  }

  Future<void> pumpList(
    WidgetTester tester,
    NotificationsController controller, {
    ValueChanged<AppNotification>? onOpen,
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          // The sheet scrolls its content, so the list is laid out with no
          // height limit, as here.
          body: SingleChildScrollView(
            child: NotificationsList(
              controller: controller,
              onOpen: onOpen ?? (_) {},
            ),
          ),
        ),
      ),
    );
  }

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('lists each notification and reports a tap (${size.width})', (
      tester,
    ) async {
      final controller = build(
        () async => [
          _due,
          AppNotification(
            type: NotificationType.backupStale,
            link: '/admin/storage',
            lastBackupAt: DateTime(2026, 9, 1, 10),
          ),
        ],
      );
      await controller.load();
      final opened = <AppNotification>[];
      await pumpList(tester, controller, onOpen: opened.add, size: size);
      expect(tester.takeException(), isNull);
      expect(find.text('Back up this Quark'), findsOneWidget);
      expect(find.textContaining('Never backed up'), findsOneWidget);
      expect(find.text('Your backup is out of date'), findsOneWidget);
      expect(find.textContaining('Sep 1, 2026'), findsOneWidget);
      expect(
        find.text('Manage notifications in Settings → Notifications.'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(dueTile));
      expect(opened, [_due]);
    });

    testWidgets('a failed first load can be tried again (${size.width})', (
      tester,
    ) async {
      var fails = true;
      final controller = build(() async {
        if (fails) throw const ApiException(500);
        return const [_due];
      });
      await controller.load();
      await pumpList(tester, controller, size: size);
      expect(tester.takeException(), isNull);
      expect(
        find.text(
          Errors.message(const ApiException(500), 'load your notifications'),
        ),
        findsOneWidget,
      );

      fails = false;
      await tester.tap(find.byKey(retry));
      await tester.pumpAndSettle();
      expect(find.byKey(retry), findsNothing);
      expect(find.byKey(dueTile), findsOneWidget);
    });

    testWidgets('an empty list says so (${size.width})', (tester) async {
      final controller = build(() async => const []);
      await controller.load();
      await pumpList(tester, controller, size: size);
      expect(tester.takeException(), isNull);
      expect(find.text("You're all caught up"), findsOneWidget);
    });
  }

  testWidgets('shows a loader until the first answer only', (tester) async {
    final answers = <Completer<List<AppNotification>>>[];
    final controller = build(() {
      final answer = Completer<List<AppNotification>>();
      answers.add(answer);
      return answer.future;
    });
    unawaited(controller.load());
    await pumpList(tester, controller);
    expect(find.byType(QuarkLoader), findsOneWidget);

    answers.single.complete(const [_due]);
    await tester.pump();
    expect(find.byType(QuarkLoader), findsNothing);
    expect(find.byKey(dueTile), findsOneWidget);

    unawaited(controller.load());
    await tester.pump();
    expect(find.byType(QuarkLoader), findsNothing);
    expect(find.byKey(dueTile), findsOneWidget, reason: 'rows stay up');
    answers.last.complete(const [_due]);
    await tester.pump();
  });

  testWidgets('a stale backup with no date still reads as a sentence', (
    tester,
  ) async {
    final controller = build(
      () async => const [
        AppNotification(type: NotificationType.backupStale, link: '/x'),
      ],
    );
    await controller.load();
    await pumpList(tester, controller);
    expect(find.textContaining('Backup is out of date'), findsOne);
  });

  // #4843: a due calendar reminder, one row per occurrence.
  testWidgets('a calendar reminder says the event and opens its day', (
    tester,
  ) async {
    final opened = <AppNotification>[];
    final soon = DateTime.now().add(const Duration(minutes: 20, seconds: 30));
    final today = DateTime.now();
    final controller = build(
      () async => [
        AppNotification(
          type: NotificationType.calendarReminder,
          link: '/calendar?date=2026-03-08',
          eventId: 7,
          eventTitle: 'Dentist',
          startsAt: soon,
        ),
        AppNotification(
          type: NotificationType.calendarReminder,
          link: '/calendar?date=2026-03-08',
          eventId: 8,
          eventTitle: "Ada's recital",
          startsAt: DateTime(today.year, today.month, today.day),
          allDay: true,
        ),
      ],
    );
    await controller.load();
    await pumpList(tester, controller, onOpen: opened.add);
    expect(find.text('Dentist · starts in 20 min'), findsOneWidget);
    expect(find.text("Ada's recital · today"), findsOneWidget);
    final tile = ValueKey(
      'notification_tile_calendar_reminder_7_${soon.millisecondsSinceEpoch}',
    );
    await tester.tap(find.byKey(tile));
    expect(opened.single.eventId, 7);
  });

  // #4447: the Quark's own check found a damaged backup.
  testWidgets('a failed backup check says when and what to do', (tester) async {
    final controller = build(
      () async => [
        AppNotification(
          type: NotificationType.backupCheckFailed,
          link: '/admin/storage',
          deviceSerial: 'USB-1',
          checkedAt: DateTime(2026, 12, 8, 3),
        ),
      ],
    );
    await controller.load();
    await pumpList(tester, controller);
    expect(find.text('A backup failed its check'), findsOneWidget);
    expect(
      find.text(
        'Unreadable backup found on Dec 8, 2026. Open Storage to back up '
        'again.',
      ),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('notification_tile_backup_check_failed')),
      findsOneWidget,
    );
  });

  testWidgets(
    'renders single-feed and digest feed_new_entries without titles and dismisses on tap',
    (tester) async {
      final dismissed = <int?>[];
      final opened = <AppNotification>[];
      final controller = build(
        () async => const [
          AppNotification(
            type: NotificationType.feedNewEntries,
            link: '/feeds?feedId=42',
            entryCount: 3,
            feedCount: 1,
            feedId: 42,
            feedName: 'Tech Blog',
          ),
          AppNotification(
            type: NotificationType.feedNewEntries,
            link: '/feeds',
            entryCount: 12,
            feedCount: 4,
            digest: true,
          ),
        ],
        dismissFeedNotifications: ({feedId}) async => dismissed.add(feedId),
      );
      await controller.load();
      await pumpList(tester, controller, onOpen: opened.add);
      expect(tester.takeException(), isNull);

      expect(find.text('New feed articles'), findsOneWidget);
      expect(find.text('3 new articles in Tech Blog'), findsOneWidget);
      expect(find.text('Feed digest'), findsOneWidget);
      expect(find.text('12 new articles in 4 feeds'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('notification_tile_feed_new_entries')),
      );
      await tester.pump();
      expect(dismissed, [42]);
      expect(opened.single.link, '/feeds?feedId=42');

      await tester.tap(
        find.byKey(const ValueKey('notification_tile_feed_new_entries_digest')),
      );
      await tester.pump();
      expect(dismissed, [42, null]);
      expect(opened.last.link, '/feeds');
    },
  );

  // #5223: the only admin is asked to name a second one.
  testWidgets('one_admin asks for a second adult', (tester) async {
    final opened = <AppNotification>[];
    final controller = build(
      () async => const [
        AppNotification(
          type: NotificationType.oneAdmin,
          link: '/settings/people',
        ),
      ],
    );
    await controller.load();
    await pumpList(tester, controller, onOpen: opened.add);
    expect(find.text('Name a second adult'), findsOneWidget);
    expect(
      find.text("You're the only admin. Add a second admin in People."),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('notification_tile_one_admin')));
    expect(opened.single.link, '/settings/people');
  });

  // #4182: a count and the album's name, never what anyone wrote.
  testWidgets('photo_comments counts new comments in an album', (tester) async {
    final opened = <AppNotification>[];
    final controller = build(
      () async => const [
        AppNotification(
          type: NotificationType.photoComments,
          link: '/photos?album=7',
          albumId: 7,
          albumName: 'Summer 2026',
          commentCount: 3,
        ),
        AppNotification(
          type: NotificationType.photoComments,
          link: '/photos?album=9',
          albumId: 9,
          albumName: 'Dogs',
          commentCount: 1,
        ),
      ],
    );
    await controller.load();
    await pumpList(tester, controller, onOpen: opened.add);
    expect(find.text('New comments on photos'), findsNWidgets(2));
    expect(find.text('3 new comments in Summer 2026'), findsOneWidget);
    expect(find.text('1 new comment in Dogs'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('notification_tile_photo_comments_9')),
    );
    expect(opened.single.link, '/photos?album=9');
  });

  // #5448: one event reads as its sentence, several as a count, and neither
  // ever shows a path or a reason.
  testWidgets('account_activity says what was done to the account', (
    tester,
  ) async {
    final opened = <AppNotification>[];
    final controller = build(
      () async => const [
        AppNotification(
          type: NotificationType.accountActivity,
          link: '/settings/account',
          activityCount: 1,
          activityAction: 'account.promoted_admin',
          activityActor: 'alex',
        ),
      ],
    );
    await controller.load();
    await pumpList(tester, controller, onOpen: opened.add);
    expect(find.text('A change to your account'), findsOneWidget);
    expect(
      find.text('alex made you an admin. Open Settings to see it.'),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(const ValueKey('notification_tile_account_activity')),
    );
    expect(opened.single.link, '/settings/account');
  });

  testWidgets('several activity events read as a count', (tester) async {
    final controller = build(
      () async => const [
        AppNotification(
          type: NotificationType.accountActivity,
          link: '/settings/account',
          activityCount: 3,
          activityAction: 'account.disabled',
          activityActor: 'alex',
        ),
        AppNotification(
          type: NotificationType.householdActivity,
          link: '/settings/people',
          activityCount: 1,
          activityAction: 'account.deleted',
          activityActor: 'alex',
          activityTarget: 'sam',
        ),
      ],
    );
    await controller.load();
    await pumpList(tester, controller);
    expect(
      find.text(
        '3 changes were made to your account. Open Settings to see them.',
      ),
      findsOneWidget,
    );
    expect(find.text('A change to who uses this Quark'), findsOneWidget);
    expect(
      find.text("alex deleted sam's account. Open People to see it."),
      findsOneWidget,
    );
  });

  // #6086: backup_key_unconfirmed reminds admins to write down the Backup Key.
  testWidgets(
    'backup_key_unconfirmed asks admin to write down the Backup Key',
    (tester) async {
      final opened = <AppNotification>[];
      final controller = build(
        () async => const [
          AppNotification(
            type: NotificationType.backupKeyUnconfirmed,
            link: '/settings/storage',
          ),
        ],
      );
      await controller.load();
      await pumpList(tester, controller, onOpen: opened.add);

      expect(find.text('Write down your Backup Key'), findsOneWidget);
      expect(
        find.textContaining('16-word Backup Key on a new Quark'),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('notification_tile_backup_key_unconfirmed')),
      );
      expect(opened.single.link, '/settings/storage');
    },
  );
}
