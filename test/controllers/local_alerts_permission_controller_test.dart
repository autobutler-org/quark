import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quark/controllers/calendar_alerts_controller.dart';
import 'package:quark/controllers/chat_alerts_controller.dart';
import 'package:quark/controllers/chat_unread_controller.dart';
import 'package:quark/controllers/local_alerts_permission_controller.dart';
import 'package:quark/controllers/morning_summary_controller.dart';
import 'package:quark/models/calendar_event.dart';
import 'package:quark/services/calendar_alerts_prefs.dart';
import 'package:quark/services/events_service.dart';
import 'package:quark/services/local_alerts.dart';
import 'package:quark/services/morning_summary_prefs.dart';

/// #5469: single source of truth for OS notification permission shared by
/// Calendar alerts, Morning summary, and Chat alerts.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('refusal persists isBlocked across controller restart and clears on '
      'app resume once enabled in phone settings', () async {
    var allowed = false;
    var asked = false;

    LocalAlertsPermissionController makeController() =>
        LocalAlertsPermissionController(
          isSupported: () => true,
          areAllowed: () async => allowed,
          askPermission: () async => allowed,
          loadAsked: () async => asked,
          saveAsked: () async => asked = true,
        );

    final first = makeController();
    addTearDown(first.dispose);
    await first.start();
    expect(first.hasLoaded, isTrue);
    expect(first.isAllowed, isFalse);
    expect(first.isBlocked, isFalse);

    expect(await first.requestPermission(), isFalse);
    expect(asked, isTrue);
    expect(first.isBlocked, isTrue);

    // Simulating a full app restart: a fresh controller reads the persisted
    // asked flag and remains blocked without requiring another OS prompt.
    final restarted = makeController();
    addTearDown(restarted.dispose);
    await restarted.start();
    expect(restarted.isBlocked, isTrue);
    expect(restarted.isAllowed, isFalse);

    // User enables notifications in phone Settings and returns to Quark.
    allowed = true;
    for (final state in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(state);
    }
    await pumpEventQueue();
    expect(restarted.isAllowed, isTrue);
    expect(restarted.isBlocked, isFalse);
  });

  test('granting permission once updates Calendar, Chat, and Morning Summary '
      'controllers together', () async {
    var allowed = false;
    var allowWhenAsked = true;
    var asked = false;
    final events = StreamController<FileEvent>.broadcast();
    final session = ValueNotifier<String?>('token');
    final activeHost = ValueNotifier<String?>('https://quark.local');
    addTearDown(() async {
      await events.close();
      session.dispose();
      activeHost.dispose();
    });

    final permission = LocalAlertsPermissionController(
      isSupported: () => true,
      areAllowed: () async => allowed,
      askPermission: () async => allowed = allowWhenAsked,
      loadAsked: () async => asked,
      saveAsked: () async => asked = true,
    );
    addTearDown(permission.dispose);

    final now = DateTime(2026, 12, 16, 6);
    final scheduled = <int, LocalAlert>{};
    var calendarState = CalendarAlertsPrefs.initial;
    MorningSummarySettings summaryState = (enabled: true, minuteOfDay: 7 * 60);
    final dentist = CalendarEvent(
      id: 1,
      title: 'Dentist',
      start: DateTime(2026, 12, 16, 15).toUtc(),
      end: DateTime(2026, 12, 16, 16).toUtc(),
      reminderMinutes: 15,
    );

    final calendar = CalendarAlertsController(
      permission: permission,
      listEvents: (from, to) async => [dentist],
      scheduleAlert: (alert) async => scheduled[alert.id] = alert,
      cancelAlert: (id) async => scheduled.remove(id),
      loadState: () async => calendarState,
      saveState: (s) async => calendarState = s,
      events: () => events.stream,
      session: () => session,
      activeHost: () => activeHost,
      loadRemindEveryone: () async => false,
      clock: () => now,
    );
    final unread = ChatUnreadController(
      listChannels: () async => const [],
      markRead: (channelId, messageId) => throw UnimplementedError(),
      markBranchRead: (rootId, messageId) => throw UnimplementedError(),
      currentUserId: () => 7,
      events: events.stream,
    );
    final chat = ChatAlertsController(
      permission: permission,
      loadMySettings: () async => const {},
      updateMySettings: (change) async => change(const {}),
      listChannels: () async => const [],
      showAlert: (_) async {},
      loadAsked: () async => false,
      saveAsked: () async {},
      unread: unread,
      events: () => events.stream,
      session: () => session,
      userId: () => 7,
      clock: () => now,
    );
    final morning = MorningSummaryController(
      permission: permission,
      listEvents: (from, to) async => [dentist],
      loadMySettings: () async => const {},
      scheduleAlert: (alert) async => scheduled[alert.id] = alert,
      cancelAlert: (id) async => scheduled.remove(id),
      loadSettings: () async => summaryState,
      saveSettings: (s) async => summaryState = s,
      isSignedIn: () => true,
      use24Hour: () => false,
      events: () => events.stream,
      clock: () => now,
    );
    addTearDown(() {
      calendar.dispose();
      chat.dispose();
      unread.dispose();
      morning.dispose();
    });

    await calendar.start();
    await chat.start();
    await morning.load();

    expect(chat.isAllowed, isFalse);
    expect(calendar.shouldAsk, isTrue);
    expect(scheduled, isEmpty);

    // Granting permission through the shared controller updates all three.
    expect(await permission.requestPermission(), isTrue);
    await pumpEventQueue();

    expect(chat.isAllowed, isTrue);
    expect(chat.isBlocked, isFalse);
    expect(calendar.isBlocked, isFalse);
    expect(morning.alertsBlocked, isFalse);
    expect(scheduled.values.any((a) => a.title.contains('Dentist')), isTrue);
  });
}
