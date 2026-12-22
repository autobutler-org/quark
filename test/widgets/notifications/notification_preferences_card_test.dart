import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/notifications_controller.dart';
import 'package:quark/models/app_notification.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/utils/error_text.dart';
import 'package:quark/widgets/notifications/notification_preferences_card.dart';
import 'package:quark_widgets/quark_widgets.dart';

import '../../support/tap_target_guidelines.dart' show setViewport;

/// #2493: the Settings switches that turn each notification type on or off.
void main() {
  const dueToggle = ValueKey('notification_toggle_backup_due');
  const staleToggle = ValueKey('notification_toggle_backup_stale');
  const feedToggle = ValueKey('notification_toggle_feed_new_entries');
  const oneAdminToggle = ValueKey('notification_toggle_one_admin');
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
      saveQuietHours:
          saveQuiet ??
          (hours) async {
            if (saveError != null) throw saveError!;
            storedQuietHours = hours;
            return hours;
          },
      events: () => const Stream<FileEvent>.empty(),
      session: () => ValueNotifier('token'),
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
    testWidgets('shows a switch per type and saves a flip (${size.width})', (
      tester,
    ) async {
      stored = {'backup_stale'};
      await pumpCard(tester, build(), size: size);
      expect(tester.takeException(), isNull);
      expect(find.text('Notifications'), findsOneWidget);
      expect(find.byType(Card), findsNothing);
      expect(
        find.byType(Divider),
        findsNWidgets(NotificationType.values.length),
      );
      expect(
        find.byType(SwitchListTile),
        findsNWidgets(NotificationType.values.length + 1),
      );
      expect(isOn(tester, dueToggle), isTrue);
      expect(isOn(tester, staleToggle), isFalse);
      expect(isOn(tester, oneAdminToggle), isTrue);

      await tester.tap(find.byKey(dueToggle));
      await tester.pumpAndSettle();
      expect(stored, {'backup_stale', 'backup_due'});
      expect(isOn(tester, dueToggle), isFalse);

      await tester.tap(find.byKey(staleToggle));
      await tester.pumpAndSettle();
      expect(stored, {'backup_due'});
      expect(isOn(tester, staleToggle), isTrue);
    });

    testWidgets('a refused save flips back and says why (${size.width})', (
      tester,
    ) async {
      saveError = const ApiException(500);
      await pumpCard(tester, build(), size: size);
      await tester.tap(find.byKey(dueToggle));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(isOn(tester, dueToggle), isTrue);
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
      expect(isOn(tester, dueToggle), isTrue);
    });
  }

  testWidgets('shows a loader until the choices arrive', (tester) async {
    final answer = Completer<Set<String>>();
    final controller = build(read: () => answer.future);
    setViewport(tester, const Size(360, 640));
    await tester.pumpWidget(
      MaterialApp(
        theme: QuarkTheme.light(themeColor: QuarkThemeColor.classic),
        // The Settings tab scrolls its cards, as pumpCard's ListView does.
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

    answer.complete({'backup_due'});
    await tester.pumpAndSettle();
    expect(find.byType(QuarkLoader), findsNothing);
    expect(isOn(tester, dueToggle), isFalse);
  });

  testWidgets('the switches are disabled while a save is in flight', (
    tester,
  ) async {
    final answer = Completer<Set<String>>();
    await pumpCard(tester, build(save: (_, _) => answer.future));
    await tester.tap(find.byKey(dueToggle));
    await tester.pump();
    expect(isOn(tester, dueToggle), isFalse, reason: 'flips at once');
    expect(
      tester.widget<SettingsRow>(find.byKey(staleToggle)).onChanged,
      isNull,
    );
    answer.complete({'backup_due'});
    await tester.pumpAndSettle();
    expect(
      tester.widget<SettingsRow>(find.byKey(staleToggle)).onChanged,
      isNotNull,
    );
  });

  testWidgets(
    'non-admin sees only feed notifications and quiet hours, and toggling quiet hours reveals start/end pickers',
    (tester) async {
      await pumpCard(tester, build(), isAdmin: false);
      expect(find.byKey(dueToggle), findsNothing);
      expect(find.byKey(staleToggle), findsNothing);
      expect(find.byKey(oneAdminToggle), findsNothing);
      expect(find.byKey(feedToggle), findsOneWidget);
      expect(find.byKey(quietToggle), findsOneWidget);
      expect(find.byKey(quietStart), findsNothing);
      expect(find.byKey(quietEnd), findsNothing);

      await tester.tap(find.byKey(quietToggle));
      await tester.pumpAndSettle();
      expect(storedQuietHours.enabled, isTrue);
      expect(find.byKey(quietStart), findsOneWidget);
      expect(find.byKey(quietEnd), findsOneWidget);
    },
  );
}
