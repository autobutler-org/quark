import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/notifications/notification_copy.dart';
import 'package:quark/widgets/notifications/notification_preferences_card.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// #2493, #5469: the Settings switches for in-app notifications, quiet hours,
/// and consolidated admin alerts.
void main() {
  const backupsToggle = ValueKey('notification_toggle_backups');
  const cameraToggle = ValueKey('notification_toggle_camera_card');
  const oneAdminToggle = ValueKey('notification_toggle_one_admin');
  const calendarToggle = ValueKey('notification_toggle_calendar_reminder');
  const feedToggle = ValueKey('notification_toggle_feed_new_entries');
  const photoCommentsToggle = ValueKey('notification_toggle_photo_comments');
  const quietToggle = ValueKey('notification_quiet_hours_toggle');
  const quietStart = ValueKey('notification_quiet_hours_start');
  const quietEnd = ValueKey('notification_quiet_hours_end');
  const retry = ValueKey('notification_preferences_retry');

  late Set<String> stored;
  late NotificationQuietHours storedQuietHours;
  Object? readError;
  Object? saveError;

  NotificationsController build({
    Future<Set<String>> Function()? read,
    Future<Set<String>> Function(NotificationType type, bool enabled)? save,
    Future<Set<String>> Function(
      Iterable<NotificationType> types,
      bool enabled,
    )?
    saveGroup,
    Future<NotificationQuietHours> Function(NotificationQuietHours hours)?
    saveQuiet,
  }) {
    final controller = NotificationsController(
      listNotifications: () async => const NotificationList([]),
      readDisabled:
          read ??
          () async {
            if (readError != null) throw readError!;
            return {...stored};
          },
      readQuietHours: () async {
        if (readError != null) throw readError!;
        return storedQuietHours;
      },
      saveEnabled:
          save ??
          (type, enabled) async {
            if (saveError != null) throw saveError!;
            enabled ? stored.remove(type.wire) : stored.add(type.wire);
            return {...stored};
          },
      saveGroupEnabled:
          saveGroup ??
          (types, enabled) async {
            if (saveError != null) throw saveError!;
            final wires = {for (final t in types) t.wire};
            enabled ? stored.removeAll(wires) : stored.addAll(wires);
            return {...stored};
          },
      saveQuietHours:
          saveQuiet ??
          (hours) async {
            if (saveError != null) throw saveError!;
            storedQuietHours = hours;
            return hours;
          },
      events: () => const Stream<FileEvent>.empty(),
      session: () => ValueNotifier('token'),
      utcOffsetMinutes: () => 0,
    );
    addTearDown(controller.dispose);
    return controller;
  }

  setUp(() {
    stored = {};
    storedQuietHours = const NotificationQuietHours();
    readError = null;
    saveError = null;
  });

  Future<void> pumpCard(
    WidgetTester tester,
    NotificationsController controller, {
    bool isAdmin = true,
    bool hasCalendar = true,
    bool hasFeeds = true,
    bool hasPhotos = true,
    Size size = const Size(1280, 800),
  }) async {
    setViewport(tester, size);
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              NotificationPreferencesCard(
                controller: controller,
                isAdmin: isAdmin,
                hasCalendar: hasCalendar,
                hasFeeds: hasFeeds,
                hasPhotos: hasPhotos,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  bool isOn(WidgetTester tester, Key key) =>
      tester.widget<SettingsRow>(find.byKey(key)).value!;

  for (final size in [const Size(360, 640), const Size(1280, 800)]) {
    testWidgets('consolidates backup switches and saves flips (${size.width})', (
      tester,
    ) async {
      await pumpCard(tester, build(), size: size);
      expect(tester.takeException(), isNull);
      expect(find.text('In-app notifications'), findsOneWidget);
      expect(find.text('Admin alerts'), findsOneWidget);
      expect(find.byType(Card), findsNothing);
      // 4 personal (with Changes to my account, #5448) + Quiet hours + 4 admin
      // (Backup alerts, Camera card, Only one admin, Changes to other accounts).
      expect(find.byType(SwitchListTile), findsNWidgets(9));
      expect(
        find.byKey(const ValueKey('notification_toggle_account_activity')),
        findsOneWidget,
      );
      expect(
        find.text(NotificationType.accountActivity.settingDescription),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('notification_toggle_household_activity')),
        findsOneWidget,
      );
      expect(
        find.text(NotificationType.householdActivity.settingDescription),
        findsOneWidget,
      );
      expect(
        find.text(NotificationType.oneAdmin.settingDescription),
        findsOneWidget,
      );
      expect(
        find.text(NotificationType.feedNewEntries.settingDescription),
        findsOneWidget,
      );
      expect(isOn(tester, backupsToggle), isTrue);
      expect(isOn(tester, cameraToggle), isTrue);
      expect(isOn(tester, oneAdminToggle), isTrue);

      await tester.ensureVisible(find.byKey(backupsToggle));
      await tester.tap(find.byKey(backupsToggle));
      await tester.pumpAndSettle();
      expect(
        stored,
        equals({for (final t in NotificationType.backupTypes) t.wire}),
      );
      expect(isOn(tester, backupsToggle), isFalse);

      await tester.tap(find.byKey(backupsToggle));
      await tester.pumpAndSettle();
      expect(stored, isEmpty);
      expect(isOn(tester, backupsToggle), isTrue);
    });

    testWidgets('a refused save flips back and says why (${size.width})', (
      tester,
    ) async {
      saveError = const ApiException(500);
      await pumpCard(tester, build(), size: size);
      await tester.ensureVisible(find.byKey(backupsToggle));
      await tester.tap(find.byKey(backupsToggle));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(isOn(tester, backupsToggle), isTrue);
      expect(
        find.text(Errors.message(const ApiException(500), 'save the setting')),
        findsOneWidget,
      );
      expect(
        find.byKey(retry),
        findsNothing,
        reason: 'the switch is the retry',
      );
    });

    testWidgets('a failed read can be tried again (${size.width})', (
      tester,
    ) async {
      readError = const ApiException(500);
      await pumpCard(tester, build(), size: size);
      expect(tester.takeException(), isNull);
      expect(find.byType(SwitchListTile), findsNothing);
      expect(
        find.text(
          Errors.message(
            const ApiException(500),
            'load your notification settings',
          ),
        ),
        findsOneWidget,
      );

      readError = null;
      await tester.tap(find.byKey(retry));
      await tester.pumpAndSettle();
      expect(find.byKey(retry), findsNothing);
      expect(isOn(tester, backupsToggle), isTrue);
    });
  }

  testWidgets('shows a loader until the choices arrive', (tester) async {
    final answer = Completer<Set<String>>();
    final controller = build(read: () => answer.future);
    setViewport(tester, const Size(360, 640));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        home: Scaffold(
          body: SingleChildScrollView(
            child: NotificationPreferencesCard(controller: controller),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(QuarkLoader), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);

    answer.complete({for (final t in NotificationType.backupTypes) t.wire});
    await tester.pumpAndSettle();
    expect(find.byType(QuarkLoader), findsNothing);
    expect(isOn(tester, backupsToggle), isFalse);
  });

  testWidgets('the switches are disabled while a save is in flight', (
    tester,
  ) async {
    final answer = Completer<Set<String>>();
    await pumpCard(tester, build(saveGroup: (_, _) => answer.future));
    await tester.ensureVisible(find.byKey(backupsToggle));
    await tester.tap(find.byKey(backupsToggle));
    await tester.pump();
    expect(isOn(tester, backupsToggle), isFalse, reason: 'flips at once');
    expect(
      tester.widget<SettingsRow>(find.byKey(oneAdminToggle)).onChanged,
      isNull,
    );
    answer.complete({for (final t in NotificationType.backupTypes) t.wire});
    await tester.pumpAndSettle();
    expect(
      tester.widget<SettingsRow>(find.byKey(oneAdminToggle)).onChanged,
      isNotNull,
    );
  });

  testWidgets(
    'non-admin sees only granted app toggles and accurate quiet hours',
    (tester) async {
      await pumpCard(tester, build(), isAdmin: false);
      expect(find.byKey(backupsToggle), findsNothing);
      expect(find.byKey(cameraToggle), findsNothing);
      expect(find.byKey(oneAdminToggle), findsNothing);
      expect(find.byKey(calendarToggle), findsOneWidget);
      expect(find.byKey(feedToggle), findsOneWidget);
      expect(find.byKey(photoCommentsToggle), findsOneWidget);
      expect(find.byKey(quietToggle), findsOneWidget);
      expect(
        find.textContaining('feed and photo comment alerts'),
        findsOneWidget,
      );
      expect(find.byKey(quietStart), findsNothing);
      expect(find.byKey(quietEnd), findsNothing);

      await tester.tap(find.byKey(quietToggle));
      await tester.pumpAndSettle();
      expect(storedQuietHours.enabled, isTrue);
      expect(find.byKey(quietStart), findsOneWidget);
      expect(find.byKey(quietEnd), findsOneWidget);
    },
  );

  testWidgets('hides switches and quiet hours for apps not granted', (
    tester,
  ) async {
    await pumpCard(
      tester,
      build(),
      isAdmin: false,
      hasCalendar: true,
      hasFeeds: false,
      hasPhotos: false,
    );
    expect(find.byKey(calendarToggle), findsOneWidget);
    expect(find.byKey(feedToggle), findsNothing);
    expect(find.byKey(photoCommentsToggle), findsNothing);
    expect(find.byKey(quietToggle), findsNothing);
  });
}
